package store

import (
	"context"
	"database/sql"
	"path/filepath"
	"strings"
	"testing"

	"mini-chat/server/internal/model"
)

// newLegacyDB creates a database shaped like the pre-v1.2 schema. withClientID
// controls whether the messages table already has the v1.1 client_id column;
// duplicate inserts two rows sharing (sender_id, client_id).
func newLegacyDB(t *testing.T, withClientID, duplicate bool) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "legacy.db")
	db, err := sql.Open("sqlite", dsnFor(path))
	if err != nil {
		t.Fatalf("open legacy db: %v", err)
	}
	defer func() {
		if err := db.Close(); err != nil {
			t.Fatalf("close legacy db: %v", err)
		}
	}()
	db.SetMaxOpenConns(1)

	messagesSchema := `CREATE TABLE messages (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		conversation_id INTEGER NOT NULL REFERENCES conversations(id),
		sender_id INTEGER NOT NULL REFERENCES users(id),
		type TEXT NOT NULL DEFAULT 'text',
		content TEXT NOT NULL,
		created_at TEXT NOT NULL
	)`
	if withClientID {
		messagesSchema = `CREATE TABLE messages (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			conversation_id INTEGER NOT NULL REFERENCES conversations(id),
			sender_id INTEGER NOT NULL REFERENCES users(id),
			type TEXT NOT NULL DEFAULT 'text',
			content TEXT NOT NULL,
			client_id TEXT,
			created_at TEXT NOT NULL
		)`
	}
	schema := []string{
		`CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE COLLATE NOCASE, password_hash TEXT NOT NULL, nickname TEXT NOT NULL, avatar_color TEXT NOT NULL, created_at TEXT NOT NULL)`,
		`CREATE TABLE conversations (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL CHECK (type IN ('dm', 'group')), name TEXT, dm_key TEXT UNIQUE, created_by INTEGER NOT NULL REFERENCES users(id), created_at TEXT NOT NULL)`,
		`CREATE TABLE conversation_members (conversation_id INTEGER NOT NULL REFERENCES conversations(id), user_id INTEGER NOT NULL REFERENCES users(id), joined_at TEXT NOT NULL, last_read_message_id INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (conversation_id, user_id))`,
		messagesSchema,
	}
	now := model.Now()
	for _, stmt := range schema {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatalf("create legacy schema: %v", err)
		}
	}
	setup := []string{
		`INSERT INTO users (id, username, password_hash, nickname, avatar_color, created_at) VALUES (1, 'alice', 'x', 'Alice', '#000000', '` + now + `')`,
		`INSERT INTO conversations (id, type, name, dm_key, created_by, created_at) VALUES (1, 'dm', NULL, '1:2', 1, '` + now + `')`,
		`INSERT INTO conversation_members (conversation_id, user_id, joined_at, last_read_message_id) VALUES (1, 1, '` + now + `', 0)`,
	}
	for _, stmt := range setup {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatalf("seed legacy db: %v", err)
		}
	}

	insertMessage := func(content, clientID string) {
		var err error
		if withClientID {
			if clientID == "" {
				_, err = db.Exec(`INSERT INTO messages (conversation_id, sender_id, type, content, client_id, created_at) VALUES (1, 1, 'text', ?, NULL, ?)`, content, now)
			} else {
				_, err = db.Exec(`INSERT INTO messages (conversation_id, sender_id, type, content, client_id, created_at) VALUES (1, 1, 'text', ?, ?, ?)`, content, clientID, now)
			}
		} else {
			_, err = db.Exec(`INSERT INTO messages (conversation_id, sender_id, type, content, created_at) VALUES (1, 1, 'text', ?, ?)`, content, now)
		}
		if err != nil {
			t.Fatalf("insert legacy message: %v", err)
		}
	}

	if duplicate {
		insertMessage("legacy-a", "dup-key")
		insertMessage("legacy-b", "dup-key")
	} else {
		insertMessage("legacy", "")
	}
	return path
}

func indexExists(t *testing.T, s *Store, name string) bool {
	t.Helper()
	var count int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = ?`, name).Scan(&count); err != nil {
		t.Fatalf("query sqlite_master: %v", err)
	}
	return count > 0
}

func queryPlan(t *testing.T, s *Store, query string, args ...any) string {
	t.Helper()
	rows, err := s.db.Query(`EXPLAIN QUERY PLAN `+query, args...)
	if err != nil {
		t.Fatalf("explain query: %v", err)
	}
	defer rows.Close()
	var details []string
	for rows.Next() {
		var (
			id, parent, notUsed int
			detail              string
		)
		if err := rows.Scan(&id, &parent, &notUsed, &detail); err != nil {
			t.Fatalf("scan query plan: %v", err)
		}
		details = append(details, detail)
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("iterate query plan: %v", err)
	}
	return strings.Join(details, "\n")
}

func assertClientIDLookupUsesIndex(t *testing.T, s *Store, indexName string) {
	t.Helper()
	plan := queryPlan(t, s, messageBySenderClientSelect, 1, "dup-key")
	if strings.Contains(plan, "SCAN m") || strings.Contains(plan, "SCAN messages") {
		t.Fatalf("(sender_id, client_id) lookup falls back to a full scan:\n%s", plan)
	}
	if !strings.Contains(plan, "SEARCH m") || !strings.Contains(plan, indexName) {
		t.Fatalf("(sender_id, client_id) lookup does not use %s:\n%s", indexName, plan)
	}
}

func TestOpenAddsClientIDColumnAndUniqueIndex(t *testing.T) {
	path := newLegacyDB(t, false, false)
	s, err := Open(path)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	t.Cleanup(func() { _ = s.Close() })
	if !indexExists(t, s, clientIDIndexName) {
		t.Fatalf("%s was not created", clientIDIndexName)
	}
	if indexExists(t, s, clientIDLookupIndexName) {
		t.Fatalf("%s must not exist when the unique index is available", clientIDLookupIndexName)
	}
	assertClientIDLookupUsesIndex(t, s, clientIDIndexName)

	ctx := context.Background()
	page, _, err := s.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 1 || page[0].ClientID != nil {
		t.Fatalf("legacy page after migration: err=%v page=%+v", err, page)
	}

	first, duplicated, err := s.CreateMessageIdempotent(ctx, 1, 1, "new", "key-1", model.Now())
	if err != nil {
		t.Fatalf("create message: %v", err)
	}
	if duplicated {
		t.Fatal("first insert must not be a duplicate")
	}
	again, duplicated, err := s.CreateMessageIdempotent(ctx, 1, 1, "new", "key-1", model.Now())
	if err != nil {
		t.Fatalf("repeat create message: %v", err)
	}
	if !duplicated || again.ID != first.ID {
		t.Fatalf("repeat = (%+v, duplicated=%v), want id %d", again, duplicated, first.ID)
	}
	page, _, err = s.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 2 {
		t.Fatalf("page after idempotent insert: err=%v len=%d", err, len(page))
	}
}

func TestOpenSkipsUniqueIndexWhenLegacyDuplicatesExist(t *testing.T) {
	path := newLegacyDB(t, true, true)
	s, err := Open(path)
	if err != nil {
		t.Fatalf("open store with legacy duplicates: %v", err)
	}
	t.Cleanup(func() { _ = s.Close() })

	if indexExists(t, s, clientIDIndexName) {
		t.Fatalf("%s must be skipped when legacy duplicates exist", clientIDIndexName)
	}
	if !indexExists(t, s, clientIDLookupIndexName) {
		t.Fatalf("%s fallback index was not created", clientIDLookupIndexName)
	}
	assertClientIDLookupUsesIndex(t, s, clientIDLookupIndexName)
	ctx := context.Background()
	page, _, err := s.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 2 {
		t.Fatalf("legacy rows were not preserved: err=%v len=%d", err, len(page))
	}

	existing, duplicated, err := s.CreateMessageIdempotent(ctx, 1, 1, "retry content", "dup-key", model.Now())
	if err != nil {
		t.Fatalf("idempotent create over legacy duplicates: %v", err)
	}
	if !duplicated {
		t.Fatal("legacy duplicate key must be reported as duplicated")
	}
	if existing.ID != page[0].ID {
		t.Fatalf("existing id = %d, want earliest %d", existing.ID, page[0].ID)
	}
	page, _, err = s.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 2 {
		t.Fatalf("rows changed after retry: err=%v len=%d", err, len(page))
	}

	if _, duplicated, err := s.CreateMessageIdempotent(ctx, 1, 1, "fresh", "fresh-key", model.Now()); err != nil || duplicated {
		t.Fatalf("fresh key insert: duplicated=%v err=%v", duplicated, err)
	}
	page, _, err = s.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 3 {
		t.Fatalf("page after fresh insert: err=%v len=%d", err, len(page))
	}

	// Second startup is idempotent: no crash, no data loss, index still skipped.
	if err := s.Close(); err != nil {
		t.Fatalf("close store: %v", err)
	}
	reopened, err := Open(path)
	if err != nil {
		t.Fatalf("reopen store: %v", err)
	}
	defer reopened.Close()
	if indexExists(t, reopened, clientIDIndexName) {
		t.Fatalf("%s must stay skipped on restart", clientIDIndexName)
	}
	if !indexExists(t, reopened, clientIDLookupIndexName) {
		t.Fatalf("%s fallback index must survive a restart", clientIDLookupIndexName)
	}
	page, _, err = reopened.MessagesPage(ctx, 1, 0, 10)
	if err != nil || len(page) != 3 {
		t.Fatalf("reopened page: err=%v len=%d", err, len(page))
	}
}
