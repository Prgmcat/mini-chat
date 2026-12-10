package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"

	_ "modernc.org/sqlite"

	"mini-chat/server/internal/model"
)

// ErrNotFound is returned when a row does not exist.
var ErrNotFound = errors.New("not found")

// ErrUsernameTaken is returned when a username is already registered.
var ErrUsernameTaken = errors.New("username taken")

// Store is the SQLite persistence layer.
type Store struct {
	db *sql.DB
}

// Open opens (creating it when needed) the SQLite database at path, applies
// the schema, and enables WAL and foreign keys.
func Open(path string) (*Store, error) {
	path = strings.TrimSpace(path)
	if path == "" {
		return nil, errors.New("empty database path")
	}
	abs, err := filepath.Abs(path)
	if err != nil {
		return nil, fmt.Errorf("resolve database path: %w", err)
	}
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		return nil, fmt.Errorf("create database directory: %w", err)
	}

	dsn := dsnFor(abs)
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, fmt.Errorf("open database: %w", err)
	}
	// A single connection avoids SQLITE_BUSY under concurrent writes and keeps
	// the per-connection pragmas (WAL, foreign keys) guaranteed.
	db.SetMaxOpenConns(1)
	if err := db.Ping(); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("ping database: %w", err)
	}
	s := &Store{db: db}
	if err := s.migrate(context.Background()); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

func dsnFor(absPath string) string {
	p := filepath.ToSlash(absPath)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	u := url.URL{Scheme: "file", Path: p}
	return u.String() + "?_pragma=journal_mode(WAL)&_pragma=foreign_keys(ON)&_pragma=busy_timeout(5000)"
}

// Close closes the underlying database.
func (s *Store) Close() error { return s.db.Close() }

func (s *Store) migrate(ctx context.Context) error {
	stmts := []string{
		`CREATE TABLE IF NOT EXISTS users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL UNIQUE COLLATE NOCASE,
			password_hash TEXT NOT NULL,
			nickname TEXT NOT NULL,
			avatar_color TEXT NOT NULL,
			created_at TEXT NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS conversations (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			type TEXT NOT NULL CHECK (type IN ('dm', 'group')),
			name TEXT,
			dm_key TEXT UNIQUE,
			created_by INTEGER NOT NULL REFERENCES users(id),
			created_at TEXT NOT NULL
		)`,
		`CREATE TABLE IF NOT EXISTS conversation_members (
			conversation_id INTEGER NOT NULL REFERENCES conversations(id),
			user_id INTEGER NOT NULL REFERENCES users(id),
			joined_at TEXT NOT NULL,
			last_read_message_id INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (conversation_id, user_id)
		)`,
		`CREATE TABLE IF NOT EXISTS messages (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			conversation_id INTEGER NOT NULL REFERENCES conversations(id),
			sender_id INTEGER NOT NULL REFERENCES users(id),
			type TEXT NOT NULL DEFAULT 'text',
			content TEXT NOT NULL,
			client_id TEXT,
			created_at TEXT NOT NULL
		)`,
		`CREATE INDEX IF NOT EXISTS idx_messages_conversation_id ON messages(conversation_id, id)`,
		`CREATE INDEX IF NOT EXISTS idx_members_user ON conversation_members(user_id)`,
	}
	for _, stmt := range stmts {
		if _, err := s.db.ExecContext(ctx, stmt); err != nil {
			return fmt.Errorf("migrate: %w", err)
		}
	}
	// v1.1: persist the sender-supplied clientId. Existing databases predate
	// the column, so add it in place without rebuilding the table.
	if err := s.ensureColumn(ctx, "messages", "client_id", "TEXT"); err != nil {
		return err
	}
	// v1.2: (sender_id, client_id) is the idempotency key. Legacy rows may
	// already contain duplicates, in which case the index cannot be built;
	// keep the data and rely on the transactional insert path instead.
	if err := s.ensureClientIDIndex(ctx); err != nil {
		return err
	}
	return nil
}

const (
	clientIDIndexName       = "idx_messages_sender_client"
	clientIDLookupIndexName = "idx_messages_sender_client_lookup"
)

// ensureClientIDIndex tries to build the unique (sender_id, client_id) index.
// Legacy databases may already contain duplicate keys, so on failure it falls
// back to a non-unique index with the same predicate; lookups must never
// degrade into a full table scan. Index problems never block startup because
// application-level idempotency does not depend on the index.
func (s *Store) ensureClientIDIndex(ctx context.Context) error {
	const uniqueStmt = `CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_sender_client
		ON messages(sender_id, client_id) WHERE client_id IS NOT NULL`
	_, uniqueErr := s.db.ExecContext(ctx, uniqueStmt)
	if uniqueErr == nil {
		return nil
	}

	const fallbackStmt = `CREATE INDEX IF NOT EXISTS idx_messages_sender_client_lookup
		ON messages(sender_id, client_id) WHERE client_id IS NOT NULL`
	if _, fallbackErr := s.db.ExecContext(ctx, fallbackStmt); fallbackErr != nil {
		log.Printf("WARN: unique index %s could not be created (%v) and fallback index %s also failed (%v); continuing without an index, application-level idempotency remains active", clientIDIndexName, uniqueErr, clientIDLookupIndexName, fallbackErr)
		return nil
	}
	log.Printf("WARN: unique index %s was not created (%v); created non-unique fallback index %s so (sender_id, client_id) lookups stay indexed; application-level idempotency remains active", clientIDIndexName, uniqueErr, clientIDLookupIndexName)
	return nil
}

// ensureColumn adds column to table when it does not exist yet.
func (s *Store) ensureColumn(ctx context.Context, table, column, columnType string) error {
	rows, err := s.db.QueryContext(ctx, fmt.Sprintf(`PRAGMA table_info("%s")`, table))
	if err != nil {
		return fmt.Errorf("inspect %s columns: %w", table, err)
	}
	found := false
	for rows.Next() {
		var (
			cid          int
			name         string
			colType      string
			notNull      int
			defaultValue sql.NullString
			pk           int
		)
		if err := rows.Scan(&cid, &name, &colType, &notNull, &defaultValue, &pk); err != nil {
			rows.Close()
			return fmt.Errorf("scan %s columns: %w", table, err)
		}
		if name == column {
			found = true
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return fmt.Errorf("iterate %s columns: %w", table, err)
	}
	rows.Close()
	if found {
		return nil
	}
	if _, err := s.db.ExecContext(ctx, fmt.Sprintf(`ALTER TABLE "%s" ADD COLUMN "%s" %s`, table, column, columnType)); err != nil {
		return fmt.Errorf("add %s.%s: %w", table, column, err)
	}
	return nil
}

func isUniqueViolation(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "unique constraint") || strings.Contains(msg, "unique constraint failed")
}

// ---------------------------------------------------------------- users

// CreateUser inserts a new user, returning ErrUsernameTaken on duplicate names.
func (s *Store) CreateUser(ctx context.Context, username, passwordHash, nickname, avatarColor, createdAt string) (*model.User, error) {
	res, err := s.db.ExecContext(ctx,
		`INSERT INTO users (username, password_hash, nickname, avatar_color, created_at) VALUES (?, ?, ?, ?, ?)`,
		username, passwordHash, nickname, avatarColor, createdAt)
	if err != nil {
		if isUniqueViolation(err) {
			return nil, ErrUsernameTaken
		}
		return nil, fmt.Errorf("insert user: %w", err)
	}
	id, err := res.LastInsertId()
	if err != nil {
		return nil, fmt.Errorf("user id: %w", err)
	}
	return &model.User{
		ID:           id,
		Username:     username,
		PasswordHash: passwordHash,
		Nickname:     nickname,
		AvatarColor:  avatarColor,
		CreatedAt:    createdAt,
	}, nil
}

func scanUser(row interface{ Scan(...any) error }) (*model.User, error) {
	var u model.User
	err := row.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.Nickname, &u.AvatarColor, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return &u, nil
}

// UserByID loads a user by primary key.
func (s *Store) UserByID(ctx context.Context, id int64) (*model.User, error) {
	return scanUser(s.db.QueryRowContext(ctx,
		`SELECT id, username, password_hash, nickname, avatar_color, created_at FROM users WHERE id = ?`, id))
}

// UserByUsername loads a user by username (case-insensitive).
func (s *Store) UserByUsername(ctx context.Context, username string) (*model.User, error) {
	return scanUser(s.db.QueryRowContext(ctx,
		`SELECT id, username, password_hash, nickname, avatar_color, created_at FROM users WHERE username = ?`, username))
}

// ListOtherUsers returns every user except excludeID, ordered by id ascending.
func (s *Store) ListOtherUsers(ctx context.Context, excludeID int64) ([]model.UserPublic, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, username, nickname, avatar_color FROM users WHERE id <> ? ORDER BY id ASC`, excludeID)
	if err != nil {
		return nil, fmt.Errorf("list users: %w", err)
	}
	defer rows.Close()

	users := make([]model.UserPublic, 0)
	for rows.Next() {
		var u model.UserPublic
		if err := rows.Scan(&u.ID, &u.Username, &u.Nickname, &u.AvatarColor); err != nil {
			return nil, fmt.Errorf("scan user: %w", err)
		}
		users = append(users, u)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate users: %w", err)
	}
	return users, nil
}

// UsersExist reports whether all ids refer to existing users.
func (s *Store) UsersExist(ctx context.Context, ids []int64) (bool, error) {
	if len(ids) == 0 {
		return true, nil
	}
	placeholders := strings.TrimSuffix(strings.Repeat("?,", len(ids)), ",")
	args := make([]any, len(ids))
	for i, id := range ids {
		args[i] = id
	}
	var count int
	if err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM users WHERE id IN (`+placeholders+`)`, args...).Scan(&count); err != nil {
		return false, fmt.Errorf("count users: %w", err)
	}
	return count == len(ids), nil
}

// ---------------------------------------------------------------- conversations

type conversationRow struct {
	ID        int64
	Type      string
	Name      sql.NullString
	DmKey     sql.NullString
	CreatedAt string
}

func (s *Store) conversationRow(ctx context.Context, id int64) (*conversationRow, error) {
	var row conversationRow
	err := s.db.QueryRowContext(ctx,
		`SELECT id, type, name, dm_key, created_at FROM conversations WHERE id = ?`, id).
		Scan(&row.ID, &row.Type, &row.Name, &row.DmKey, &row.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("load conversation: %w", err)
	}
	return &row, nil
}

func (s *Store) conversationByDMKey(ctx context.Context, dmKey string) (*conversationRow, error) {
	var row conversationRow
	err := s.db.QueryRowContext(ctx,
		`SELECT id, type, name, dm_key, created_at FROM conversations WHERE dm_key = ?`, dmKey).
		Scan(&row.ID, &row.Type, &row.Name, &row.DmKey, &row.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("load dm conversation: %w", err)
	}
	return &row, nil
}

// DMKey builds the canonical dm_key for an unordered pair of users.
func DMKey(userA, userB int64) string {
	if userA > userB {
		userA, userB = userB, userA
	}
	return fmt.Sprintf("%d:%d", userA, userB)
}

// CreateOrGetDM returns the existing DM between the two users, creating it when
// needed. created reports whether a new conversation was inserted.
func (s *Store) CreateOrGetDM(ctx context.Context, userA, userB int64) (id int64, created bool, err error) {
	key := DMKey(userA, userB)
	if row, err := s.conversationByDMKey(ctx, key); err == nil {
		return row.ID, false, nil
	} else if !errors.Is(err, ErrNotFound) {
		return 0, false, err
	}

	id, err = s.createConversation(ctx, "dm", nil, &key, userA, []int64{userA, userB})
	if err == nil {
		return id, true, nil
	}
	if isUniqueViolation(err) {
		if row, lookupErr := s.conversationByDMKey(ctx, key); lookupErr == nil {
			return row.ID, false, nil
		}
	}
	return 0, false, err
}

// CreateGroup creates a group conversation owned by creatorID with the given
// member ids (creator included by the caller).
func (s *Store) CreateGroup(ctx context.Context, name string, creatorID int64, memberIDs []int64) (int64, error) {
	return s.createConversation(ctx, "group", &name, nil, creatorID, memberIDs)
}

func (s *Store) createConversation(ctx context.Context, convType string, name, dmKey *string, createdBy int64, memberIDs []int64) (int64, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, fmt.Errorf("begin conversation tx: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	var nameArg, dmKeyArg any
	if name != nil {
		nameArg = *name
	}
	if dmKey != nil {
		dmKeyArg = *dmKey
	}
	res, err := tx.ExecContext(ctx,
		`INSERT INTO conversations (type, name, dm_key, created_by, created_at) VALUES (?, ?, ?, ?, ?)`,
		convType, nameArg, dmKeyArg, createdBy, model.Now())
	if err != nil {
		return 0, err
	}
	convID, err := res.LastInsertId()
	if err != nil {
		return 0, fmt.Errorf("conversation id: %w", err)
	}
	joinedAt := model.Now()
	for _, uid := range memberIDs {
		if _, err := tx.ExecContext(ctx,
			`INSERT INTO conversation_members (conversation_id, user_id, joined_at, last_read_message_id) VALUES (?, ?, ?, 0)`,
			convID, uid, joinedAt); err != nil {
			return 0, fmt.Errorf("add conversation member: %w", err)
		}
	}
	if err := tx.Commit(); err != nil {
		return 0, fmt.Errorf("commit conversation: %w", err)
	}
	return convID, nil
}

// IsMember reports whether userID belongs to conversation convID.
func (s *Store) IsMember(ctx context.Context, convID, userID int64) (bool, error) {
	var one int
	err := s.db.QueryRowContext(ctx,
		`SELECT 1 FROM conversation_members WHERE conversation_id = ? AND user_id = ?`, convID, userID).Scan(&one)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("check membership: %w", err)
	}
	return true, nil
}

// MemberIDs returns all member user ids, ordered by joined_at.
func (s *Store) MemberIDs(ctx context.Context, convID int64) ([]int64, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT user_id FROM conversation_members WHERE conversation_id = ? ORDER BY joined_at ASC, rowid ASC`, convID)
	if err != nil {
		return nil, fmt.Errorf("list member ids: %w", err)
	}
	defer rows.Close()

	ids := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("scan member id: %w", err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate member ids: %w", err)
	}
	return ids, nil
}

func (s *Store) members(ctx context.Context, convID int64) ([]model.UserPublic, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT u.id, u.username, u.nickname, u.avatar_color
		 FROM conversation_members cm JOIN users u ON u.id = cm.user_id
		 WHERE cm.conversation_id = ?
		 ORDER BY cm.joined_at ASC, cm.rowid ASC`, convID)
	if err != nil {
		return nil, fmt.Errorf("list members: %w", err)
	}
	defer rows.Close()

	members := make([]model.UserPublic, 0)
	for rows.Next() {
		var u model.UserPublic
		if err := rows.Scan(&u.ID, &u.Username, &u.Nickname, &u.AvatarColor); err != nil {
			return nil, fmt.Errorf("scan member: %w", err)
		}
		members = append(members, u)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate members: %w", err)
	}
	return members, nil
}

func (s *Store) memberLastRead(ctx context.Context, convID, userID int64) (int64, error) {
	var lastRead int64
	err := s.db.QueryRowContext(ctx,
		`SELECT last_read_message_id FROM conversation_members WHERE conversation_id = ? AND user_id = ?`,
		convID, userID).Scan(&lastRead)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("load last read: %w", err)
	}
	return lastRead, nil
}

const messageSelectColumns = `m.id, m.conversation_id, m.sender_id, u.nickname, u.avatar_color, m.type, m.content, m.client_id, m.created_at`

const messageFromJoin = ` FROM messages m JOIN users u ON u.id = m.sender_id `

const lastMessageSelect = `SELECT ` + messageSelectColumns + messageFromJoin +
	`WHERE m.conversation_id = ? ORDER BY m.id DESC LIMIT 1`

const messageByIDSelect = `SELECT ` + messageSelectColumns + messageFromJoin + `WHERE m.id = ?`

const messageBySenderClientSelect = `SELECT ` + messageSelectColumns + messageFromJoin +
	`WHERE m.sender_id = ? AND m.client_id = ? ORDER BY m.id ASC LIMIT 1`

func scanMessage(row interface{ Scan(...any) error }) (*model.Message, error) {
	var (
		m        model.Message
		clientID sql.NullString
	)
	err := row.Scan(&m.ID, &m.ConversationID, &m.SenderID, &m.SenderNickname, &m.SenderAvatarColor, &m.Type, &m.Content, &clientID, &m.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if clientID.Valid {
		m.ClientID = &clientID.String
	}
	return &m, nil
}

func (s *Store) lastMessage(ctx context.Context, convID int64) (*model.Message, error) {
	msg, err := scanMessage(s.db.QueryRowContext(ctx, lastMessageSelect, convID))
	if errors.Is(err, ErrNotFound) {
		return nil, nil
	}
	return msg, err
}

// MessageBySenderClientID returns the message stored for the sender's
// clientId, or ErrNotFound when no such message exists.
func (s *Store) MessageBySenderClientID(ctx context.Context, senderID int64, clientID string) (*model.Message, error) {
	return scanMessage(s.db.QueryRowContext(ctx, messageBySenderClientSelect, senderID, clientID))
}

func (s *Store) unreadCount(ctx context.Context, convID, userID, lastRead int64) (int, error) {
	var count int
	err := s.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM messages
		 WHERE conversation_id = ? AND id > ? AND sender_id <> ?`,
		convID, lastRead, userID).Scan(&count)
	if err != nil {
		return 0, fmt.Errorf("count unread: %w", err)
	}
	return count, nil
}

// ConversationView assembles a conversation for the given viewer. It returns
// ErrNotFound when the conversation does not exist or the viewer is not a member.
func (s *Store) ConversationView(ctx context.Context, convID, viewerID int64) (*model.Conversation, error) {
	row, err := s.conversationRow(ctx, convID)
	if err != nil {
		return nil, err
	}
	lastRead, err := s.memberLastRead(ctx, convID, viewerID)
	if err != nil {
		return nil, err
	}
	members, err := s.members(ctx, convID)
	if err != nil {
		return nil, err
	}
	last, err := s.lastMessage(ctx, convID)
	if err != nil {
		return nil, err
	}
	unread, err := s.unreadCount(ctx, convID, viewerID, lastRead)
	if err != nil {
		return nil, err
	}

	conv := &model.Conversation{
		ID:          row.ID,
		Type:        row.Type,
		Members:     members,
		LastMessage: last,
		UnreadCount: unread,
		CreatedAt:   row.CreatedAt,
		UpdatedAt:   row.CreatedAt,
	}
	if row.Name.Valid {
		name := row.Name.String
		conv.Name = &name
	}
	if last != nil {
		conv.UpdatedAt = last.CreatedAt
	}
	return conv, nil
}

// ListConversationViews returns every conversation the viewer belongs to,
// ordered by updatedAt descending.
func (s *Store) ListConversationViews(ctx context.Context, viewerID int64) ([]*model.Conversation, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT c.id FROM conversations c
		 JOIN conversation_members cm ON cm.conversation_id = c.id
		 WHERE cm.user_id = ?`, viewerID)
	if err != nil {
		return nil, fmt.Errorf("list conversations: %w", err)
	}
	ids := make([]int64, 0)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return nil, fmt.Errorf("scan conversation id: %w", err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, fmt.Errorf("iterate conversations: %w", err)
	}
	rows.Close()

	views := make([]*model.Conversation, 0, len(ids))
	for _, id := range ids {
		conv, err := s.ConversationView(ctx, id, viewerID)
		if err != nil {
			return nil, err
		}
		views = append(views, conv)
	}
	sort.Slice(views, func(i, j int) bool {
		if views[i].UpdatedAt != views[j].UpdatedAt {
			return views[i].UpdatedAt > views[j].UpdatedAt
		}
		return views[i].ID > views[j].ID
	})
	return views, nil
}

// ---------------------------------------------------------------- messages

// InsertMessage persists a text message and returns its id. An empty clientID
// is stored as NULL (legacy or server-generated messages).
func (s *Store) InsertMessage(ctx context.Context, convID, senderID int64, content, clientID, createdAt string) (int64, error) {
	var clientArg any
	if clientID != "" {
		clientArg = clientID
	}
	res, err := s.db.ExecContext(ctx,
		`INSERT INTO messages (conversation_id, sender_id, type, content, client_id, created_at) VALUES (?, ?, 'text', ?, ?, ?)`,
		convID, senderID, content, clientArg, createdAt)
	if err != nil {
		return 0, fmt.Errorf("insert message: %w", err)
	}
	id, err := res.LastInsertId()
	if err != nil {
		return 0, fmt.Errorf("message id: %w", err)
	}
	return id, nil
}

// CreateMessageIdempotent persists a message keyed by (senderID, clientID).
// When the key already exists it returns the stored message with duplicated
// set to true and writes nothing.
func (s *Store) CreateMessageIdempotent(ctx context.Context, convID, senderID int64, content, clientID, createdAt string) (*model.Message, bool, error) {
	if clientID == "" {
		return nil, false, errors.New("clientID is required")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, false, fmt.Errorf("begin message tx: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	existing, err := scanMessage(tx.QueryRowContext(ctx, messageBySenderClientSelect, senderID, clientID))
	switch {
	case err == nil:
		return existing, true, nil
	case !errors.Is(err, ErrNotFound):
		return nil, false, fmt.Errorf("look up message by client id: %w", err)
	}

	res, err := tx.ExecContext(ctx,
		`INSERT INTO messages (conversation_id, sender_id, type, content, client_id, created_at) VALUES (?, ?, 'text', ?, ?, ?)`,
		convID, senderID, content, clientID, createdAt)
	if err != nil {
		if isUniqueViolation(err) {
			// Another writer won the race between lookup and insert.
			_ = tx.Rollback()
			msg, lookupErr := s.MessageBySenderClientID(ctx, senderID, clientID)
			if lookupErr != nil {
				return nil, false, fmt.Errorf("load concurrently inserted message: %w", lookupErr)
			}
			return msg, true, nil
		}
		return nil, false, fmt.Errorf("insert message: %w", err)
	}
	id, err := res.LastInsertId()
	if err != nil {
		return nil, false, fmt.Errorf("message id: %w", err)
	}
	msg, err := scanMessage(tx.QueryRowContext(ctx, messageByIDSelect, id))
	if err != nil {
		return nil, false, fmt.Errorf("load inserted message: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return nil, false, fmt.Errorf("commit message: %w", err)
	}
	return msg, false, nil
}

// MessagesPage returns up to limit messages older than beforeID (when > 0) in
// ascending id order. hasMore reports whether older messages exist.
func (s *Store) MessagesPage(ctx context.Context, convID, beforeID int64, limit int) ([]model.Message, bool, error) {
	query := `SELECT m.id, m.conversation_id, m.sender_id, u.nickname, u.avatar_color, m.type, m.content, m.client_id, m.created_at
		FROM messages m JOIN users u ON u.id = m.sender_id
		WHERE m.conversation_id = ?`
	args := []any{convID}
	if beforeID > 0 {
		query += ` AND m.id < ?`
		args = append(args, beforeID)
	}
	query += ` ORDER BY m.id DESC LIMIT ?`
	args = append(args, limit+1)

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, false, fmt.Errorf("list messages: %w", err)
	}
	defer rows.Close()

	messages := make([]model.Message, 0, limit+1)
	for rows.Next() {
		var (
			m        model.Message
			clientID sql.NullString
		)
		if err := rows.Scan(&m.ID, &m.ConversationID, &m.SenderID, &m.SenderNickname, &m.SenderAvatarColor, &m.Type, &m.Content, &clientID, &m.CreatedAt); err != nil {
			return nil, false, fmt.Errorf("scan message: %w", err)
		}
		if clientID.Valid {
			m.ClientID = &clientID.String
		}
		messages = append(messages, m)
	}
	if err := rows.Err(); err != nil {
		return nil, false, fmt.Errorf("iterate messages: %w", err)
	}
	hasMore := len(messages) > limit
	if hasMore {
		messages = messages[:limit]
	}
	// Reverse from DESC to ASC.
	for i, j := 0, len(messages)-1; i < j; i, j = i+1, j-1 {
		messages[i], messages[j] = messages[j], messages[i]
	}
	return messages, hasMore, nil
}

// MessageConversationID returns the conversation owning a message.
func (s *Store) MessageConversationID(ctx context.Context, messageID int64) (int64, bool, error) {
	var convID int64
	err := s.db.QueryRowContext(ctx, `SELECT conversation_id FROM messages WHERE id = ?`, messageID).Scan(&convID)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, false, nil
	}
	if err != nil {
		return 0, false, fmt.Errorf("load message conversation: %w", err)
	}
	return convID, true, nil
}

// MarkRead advances the viewer's last_read_message_id to at least messageID.
func (s *Store) MarkRead(ctx context.Context, convID, userID, messageID int64) error {
	_, err := s.db.ExecContext(ctx,
		`UPDATE conversation_members SET last_read_message_id = max(last_read_message_id, ?)
		 WHERE conversation_id = ? AND user_id = ?`, messageID, convID, userID)
	if err != nil {
		return fmt.Errorf("mark read: %w", err)
	}
	return nil
}
