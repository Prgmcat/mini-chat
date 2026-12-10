package httpapi_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"mini-chat/server/internal/auth"
	"mini-chat/server/internal/config"
	"mini-chat/server/internal/httpapi"
	"mini-chat/server/internal/model"
	"mini-chat/server/internal/realtime"
	"mini-chat/server/internal/store"
)

// ------------------------------------------------------------------ env

type testEnv struct {
	t       *testing.T
	srv     *httptest.Server
	store   *store.Store
	hub     *realtime.Hub
	baseURL string
	wsURL   string
	client  *http.Client
}

func newTestEnv(t *testing.T) *testEnv {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "mini-chat-test.db"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	hub := realtime.NewHub()
	tokens := auth.NewManager("test-secret", time.Hour)
	cfg := config.Config{Port: "0", JWTSecret: "test-secret", DBPath: "", TokenTTL: time.Hour}
	api := httpapi.NewServer(cfg, st, hub, tokens)
	srv := httptest.NewServer(api.Handler())

	env := &testEnv{
		t:       t,
		srv:     srv,
		store:   st,
		hub:     hub,
		baseURL: srv.URL,
		wsURL:   "ws" + strings.TrimPrefix(srv.URL, "http"),
		client:  &http.Client{Timeout: 5 * time.Second},
	}
	t.Cleanup(func() {
		srv.Close()
		_ = st.Close()
	})
	return env
}

func (e *testEnv) do(method, path, token string, body any) (int, []byte) {
	e.t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			e.t.Fatalf("marshal request body: %v", err)
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, e.baseURL+path, reader)
	if err != nil {
		e.t.Fatalf("build request: %v", err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		e.t.Fatalf("%s %s: %v", method, path, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		e.t.Fatalf("read response: %v", err)
	}
	return resp.StatusCode, data
}

// doRaw sends a hand-written body so tests can exercise malformed JSON.
func (e *testEnv) doRaw(method, path, token, rawBody string) (int, []byte) {
	e.t.Helper()
	req, err := http.NewRequest(method, e.baseURL+path, strings.NewReader(rawBody))
	if err != nil {
		e.t.Fatalf("build raw request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		e.t.Fatalf("%s %s: %v", method, path, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		e.t.Fatalf("read response: %v", err)
	}
	return resp.StatusCode, data
}

func decodeBody[T any](t *testing.T, data []byte) T {
	t.Helper()
	var value T
	if err := json.Unmarshal(data, &value); err != nil {
		t.Fatalf("decode response %q: %v", data, err)
	}
	return value
}

func apiErrorCode(t *testing.T, data []byte) string {
	t.Helper()
	body := decodeBody[struct {
		Error struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
	}](t, data)
	return body.Error.Code
}

func expectError(t *testing.T, status int, data []byte, wantStatus int, wantCode string) {
	t.Helper()
	if status != wantStatus {
		t.Fatalf("status = %d, want %d (body: %s)", status, wantStatus, data)
	}
	if code := apiErrorCode(t, data); code != wantCode {
		t.Fatalf("error code = %q, want %q (body: %s)", code, wantCode, data)
	}
}

// ------------------------------------------------------------------ DTOs

type userDTO struct {
	ID          int64  `json:"id"`
	Username    string `json:"username"`
	Nickname    string `json:"nickname"`
	AvatarColor string `json:"avatarColor"`
	Online      bool   `json:"online"`
}

type messageDTO struct {
	ID                int64   `json:"id"`
	ConversationID    int64   `json:"conversationId"`
	SenderID          int64   `json:"senderId"`
	SenderNickname    string  `json:"senderNickname"`
	SenderAvatarColor string  `json:"senderAvatarColor"`
	Type              string  `json:"type"`
	Content           string  `json:"content"`
	CreatedAt         string  `json:"createdAt"`
	ClientID          *string `json:"clientId"`
}

type conversationDTO struct {
	ID          int64       `json:"id"`
	Type        string      `json:"type"`
	Name        *string     `json:"name"`
	Members     []userDTO   `json:"members"`
	LastMessage *messageDTO `json:"lastMessage"`
	UnreadCount int         `json:"unreadCount"`
	UpdatedAt   string      `json:"updatedAt"`
	CreatedAt   string      `json:"createdAt"`
}

type account struct {
	ID          int64
	Username    string
	Nickname    string
	AvatarColor string
	Token       string
}

func (e *testEnv) register(username, nickname string) account {
	e.t.Helper()
	status, body := e.do(http.MethodPost, "/api/auth/register", "", map[string]any{
		"username": username,
		"password": "123456",
		"nickname": nickname,
	})
	if status != http.StatusCreated {
		e.t.Fatalf("register %s: status = %d (body: %s)", username, status, body)
	}
	resp := decodeBody[struct {
		Token string  `json:"token"`
		User  userDTO `json:"user"`
	}](e.t, body)
	if resp.Token == "" {
		e.t.Fatalf("register %s: empty token", username)
	}
	return account{
		ID:          resp.User.ID,
		Username:    resp.User.Username,
		Nickname:    resp.User.Nickname,
		AvatarColor: resp.User.AvatarColor,
		Token:       resp.Token,
	}
}

func (e *testEnv) createDM(token string, userID int64) int64 {
	e.t.Helper()
	status, body := e.do(http.MethodPost, "/api/conversations/dm", token, map[string]any{"userId": userID})
	if status != http.StatusCreated && status != http.StatusOK {
		e.t.Fatalf("create dm: status = %d (body: %s)", status, body)
	}
	resp := decodeBody[struct {
		Conversation struct {
			ID int64 `json:"id"`
		} `json:"conversation"`
	}](e.t, body)
	return resp.Conversation.ID
}

func (e *testEnv) getConversation(token string, convID int64) conversationDTO {
	e.t.Helper()
	status, body := e.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", convID), token, nil)
	if status != http.StatusOK {
		e.t.Fatalf("get conversation %d: status = %d (body: %s)", convID, status, body)
	}
	return decodeBody[struct {
		Conversation conversationDTO `json:"conversation"`
	}](e.t, body).Conversation
}

func (e *testEnv) listConversations(token string) []conversationDTO {
	e.t.Helper()
	status, body := e.do(http.MethodGet, "/api/conversations", token, nil)
	if status != http.StatusOK {
		e.t.Fatalf("list conversations: status = %d (body: %s)", status, body)
	}
	return decodeBody[struct {
		Conversations []conversationDTO `json:"conversations"`
	}](e.t, body).Conversations
}

func (e *testEnv) messages(token string, convID int64, query string) ([]messageDTO, bool, int, []byte) {
	e.t.Helper()
	path := fmt.Sprintf("/api/conversations/%d/messages", convID)
	if query != "" {
		path += "?" + query
	}
	status, body := e.do(http.MethodGet, path, token, nil)
	if status != http.StatusOK {
		return nil, false, status, body
	}
	resp := decodeBody[struct {
		Messages []messageDTO `json:"messages"`
		HasMore  bool         `json:"hasMore"`
	}](e.t, body)
	return resp.Messages, resp.HasMore, status, nil
}

// ------------------------------------------------------------------ WebSocket helpers

func (e *testEnv) dial(token string) *websocket.Conn {
	e.t.Helper()
	conn, _, err := websocket.DefaultDialer.Dial(e.wsURL+"/ws?token="+url.QueryEscape(token), nil)
	if err != nil {
		e.t.Fatalf("dial websocket: %v", err)
	}
	e.t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func readEvent(t *testing.T, conn *websocket.Conn) map[string]any {
	t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	_, data, err := conn.ReadMessage()
	if err != nil {
		t.Fatalf("websocket read: %v", err)
	}
	var event map[string]any
	if err := json.Unmarshal(data, &event); err != nil {
		t.Fatalf("websocket decode %q: %v", data, err)
	}
	return event
}

func readEventType(t *testing.T, conn *websocket.Conn, want string) map[string]any {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		_ = conn.SetReadDeadline(deadline)
		_, data, err := conn.ReadMessage()
		if err != nil {
			t.Fatalf("websocket read waiting for %q: %v", want, err)
		}
		var event map[string]any
		if err := json.Unmarshal(data, &event); err != nil {
			t.Fatalf("websocket decode %q: %v", data, err)
		}
		if event["type"] == want {
			return event
		}
	}
}

func writeEvent(t *testing.T, conn *websocket.Conn, event any) {
	t.Helper()
	if err := conn.WriteJSON(event); err != nil {
		t.Fatalf("websocket write: %v", err)
	}
}

func messageFromEvent(t *testing.T, event map[string]any) messageDTO {
	t.Helper()
	raw, err := json.Marshal(event["message"])
	if err != nil {
		t.Fatalf("marshal event message: %v", err)
	}
	var msg messageDTO
	if err := json.Unmarshal(raw, &msg); err != nil {
		t.Fatalf("decode event message: %v", err)
	}
	return msg
}

func userIDsFromSnapshot(t *testing.T, event map[string]any) []int64 {
	t.Helper()
	raw, err := json.Marshal(event["userIds"])
	if err != nil {
		t.Fatalf("marshal snapshot ids: %v", err)
	}
	var ids []int64
	if err := json.Unmarshal(raw, &ids); err != nil {
		t.Fatalf("decode snapshot ids: %v", err)
	}
	return ids
}

func containsID(ids []int64, want int64) bool {
	for _, id := range ids {
		if id == want {
			return true
		}
	}
	return false
}

func waitFor(t *testing.T, timeout time.Duration, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("condition not satisfied within %s", timeout)
}

// sendMessage sends over WS and reads the broadcast on both connections.
func sendMessage(t *testing.T, sender, receiver *websocket.Conn, convID int64, content, clientID string) messageDTO {
	t.Helper()
	writeEvent(t, sender, map[string]any{
		"type":           "message.send",
		"clientId":       clientID,
		"conversationId": convID,
		"content":        content,
	})
	senderEvent := readEventType(t, sender, "message.new")
	receiverEvent := readEventType(t, receiver, "message.new")

	if got := senderEvent["clientId"]; got != clientID {
		t.Fatalf("sender clientId = %v, want %s", got, clientID)
	}
	if got := receiverEvent["clientId"]; got != clientID {
		t.Fatalf("receiver clientId = %v, want %s", got, clientID)
	}
	senderMsg := messageFromEvent(t, senderEvent)
	receiverMsg := messageFromEvent(t, receiverEvent)
	if senderMsg.ID != receiverMsg.ID || senderMsg.Content != content {
		t.Fatalf("sender/receiver message mismatch: %+v vs %+v", senderMsg, receiverMsg)
	}
	if senderMsg.ClientID == nil || *senderMsg.ClientID != clientID {
		t.Fatalf("message.clientId = %v, want top-level %q", senderMsg.ClientID, clientID)
	}
	if receiverMsg.ClientID == nil || *receiverMsg.ClientID != clientID {
		t.Fatalf("receiver message.clientId = %v, want %q", receiverMsg.ClientID, clientID)
	}
	return senderMsg
}

// ------------------------------------------------------------------ tests

func TestHealth(t *testing.T) {
	env := newTestEnv(t)
	status, body := env.do(http.MethodGet, "/health", "", nil)
	if status != http.StatusOK {
		t.Fatalf("status = %d, want 200", status)
	}
	resp := decodeBody[struct {
		OK bool `json:"ok"`
	}](t, body)
	if !resp.OK {
		t.Fatalf("health ok = false (body: %s)", body)
	}
}

func TestRegisterValidationAndDuplicate(t *testing.T) {
	env := newTestEnv(t)

	invalid := []struct {
		name string
		body map[string]any
	}{
		{"short username", map[string]any{"username": "ab", "password": "123456", "nickname": "Ab"}},
		{"username with space", map[string]any{"username": "bad name", "password": "123456", "nickname": "Bad"}},
		{"username with dash", map[string]any{"username": "bad-name", "password": "123456", "nickname": "Bad"}},
		{"short password", map[string]any{"username": "shortpw", "password": "12345", "nickname": "Short"}},
		{"long password", map[string]any{"username": "longpw", "password": strings.Repeat("a", 65), "nickname": "Long"}},
		{"empty nickname", map[string]any{"username": "nonick", "password": "123456", "nickname": ""}},
		{"blank nickname", map[string]any{"username": "blanknick", "password": "123456", "nickname": "   "}},
		{"long nickname", map[string]any{"username": "longnick", "password": "123456", "nickname": strings.Repeat("你", 21)}},
	}
	for _, tc := range invalid {
		t.Run(tc.name, func(t *testing.T) {
			status, body := env.do(http.MethodPost, "/api/auth/register", "", tc.body)
			expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
		})
	}

	status, body := env.do(http.MethodPost, "/api/auth/register", "", map[string]any{
		"username": "  dave_1  ",
		"password": "secret1",
		"nickname": "  Dave  ",
	})
	if status != http.StatusCreated {
		t.Fatalf("register: status = %d (body: %s)", status, body)
	}
	resp := decodeBody[struct {
		Token string  `json:"token"`
		User  userDTO `json:"user"`
	}](t, body)
	if resp.Token == "" {
		t.Fatal("expected a token")
	}
	if resp.User.Username != "dave_1" || resp.User.Nickname != "Dave" {
		t.Fatalf("unexpected trimmed user: %+v", resp.User)
	}
	if resp.User.Online {
		t.Fatal("newly registered user must not be online")
	}
	if !regexp.MustCompile(`^#[0-9A-F]{6}$`).MatchString(resp.User.AvatarColor) {
		t.Fatalf("avatarColor %q is not a hex color", resp.User.AvatarColor)
	}
	if got := auth.AvatarColor("dave_1"); got != resp.User.AvatarColor {
		t.Fatalf("avatarColor = %q, want deterministic %q", resp.User.AvatarColor, got)
	}
	if strings.Contains(string(body), "password") {
		t.Fatalf("response leaks password fields: %s", body)
	}

	// Username uniqueness is case-insensitive.
	status, body = env.do(http.MethodPost, "/api/auth/register", "", map[string]any{
		"username": "DAVE_1",
		"password": "123456",
		"nickname": "Dave Two",
	})
	expectError(t, status, body, http.StatusConflict, "USERNAME_TAKEN")

	status, body = env.do(http.MethodGet, "/api/me", resp.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("/api/me: status = %d (body: %s)", status, body)
	}
	me := decodeBody[struct {
		User userDTO `json:"user"`
	}](t, body)
	if me.User.ID != resp.User.ID || me.User.Username != "dave_1" || me.User.Online {
		t.Fatalf("unexpected /api/me: %+v", me.User)
	}
}

func TestJSONBodyRejectsTrailingContent(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")

	t.Run("register trailing document", func(t *testing.T) {
		status, body := env.doRaw(http.MethodPost, "/api/auth/register", "",
			`{"username":"tailuser","password":"123456","nickname":"Tail"}{"extra":1}`)
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")

		// Retrying the same payload without the tail must still succeed, proving
		// the rejected request created no user.
		status, body = env.do(http.MethodPost, "/api/auth/register", "", map[string]any{
			"username": "tailuser", "password": "123456", "nickname": "Tail",
		})
		if status != http.StatusCreated {
			t.Fatalf("valid register after rejected tail: status = %d (body: %s)", status, body)
		}
	})

	t.Run("register trailing garbage", func(t *testing.T) {
		status, body := env.doRaw(http.MethodPost, "/api/auth/register", "",
			`{"username":"garbageuser","password":"123456","nickname":"Garbage"}garbage`)
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
	})

	t.Run("login trailing document", func(t *testing.T) {
		status, body := env.doRaw(http.MethodPost, "/api/auth/login", "",
			`{"username":"alice","password":"123456"}{"x":1}`)
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
	})

	t.Run("login accepts trailing whitespace", func(t *testing.T) {
		status, body := env.doRaw(http.MethodPost, "/api/auth/login", "",
			"{\"username\":\"alice\",\"password\":\"123456\"}\n\t ")
		if status != http.StatusOK {
			t.Fatalf("valid body with trailing whitespace: status = %d (body: %s)", status, body)
		}
	})

	t.Run("dm trailing document creates nothing", func(t *testing.T) {
		before := len(env.listConversations(alice.Token))
		status, body := env.doRaw(http.MethodPost, "/api/conversations/dm", alice.Token,
			fmt.Sprintf(`{"userId":%d}{"x":1}`, bob.ID))
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
		if after := len(env.listConversations(alice.Token)); after != before {
			t.Fatalf("conversations after rejected dm = %d, want %d", after, before)
		}
		if convID := env.createDM(alice.Token, bob.ID); convID == 0 {
			t.Fatal("valid dm stopped working")
		}
	})

	t.Run("group trailing document creates nothing", func(t *testing.T) {
		before := countGroups(env.listConversations(alice.Token))
		status, body := env.doRaw(http.MethodPost, "/api/conversations/group", alice.Token,
			fmt.Sprintf(`{"name":"TailGroup","memberIds":[%d]}{"x":1}`, bob.ID))
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
		if after := countGroups(env.listConversations(alice.Token)); after != before {
			t.Fatalf("groups after rejected request = %d, want %d", after, before)
		}
	})
}

func countGroups(conversations []conversationDTO) int {
	count := 0
	for _, conv := range conversations {
		if conv.Type == "group" {
			count++
		}
	}
	return count
}

func TestLogin(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")

	status, body := env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
		"username": "  ALICE ",
		"password": "123456",
	})
	if status != http.StatusOK {
		t.Fatalf("login: status = %d (body: %s)", status, body)
	}
	resp := decodeBody[struct {
		Token string  `json:"token"`
		User  userDTO `json:"user"`
	}](t, body)
	if resp.Token == "" || resp.User.Username != "alice" || resp.User.AvatarColor != alice.AvatarColor {
		t.Fatalf("unexpected login response: %+v", resp)
	}
	if resp.User.Online {
		t.Fatal("user without WS connection must not be online")
	}

	// Multi-byte passwords beyond bcrypt's 72-byte input limit are allowed
	// (30 Chinese characters = 90 bytes).
	unicodePassword := strings.Repeat("密", 30)
	status, body = env.do(http.MethodPost, "/api/auth/register", "", map[string]any{
		"username": "unicodepw",
		"password": unicodePassword,
		"nickname": "Unicode",
	})
	if status != http.StatusCreated {
		t.Fatalf("register unicode password: status = %d (body: %s)", status, body)
	}
	status, body = env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
		"username": "unicodepw",
		"password": unicodePassword,
	})
	if status != http.StatusOK {
		t.Fatalf("login unicode password: status = %d (body: %s)", status, body)
	}

	status, body = env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
		"username": "alice",
		"password": "wrong-password",
	})
	expectError(t, status, body, http.StatusUnauthorized, "INVALID_CREDENTIALS")

	status, body = env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
		"username": "nobody",
		"password": "123456",
	})
	expectError(t, status, body, http.StatusUnauthorized, "INVALID_CREDENTIALS")

	status, body = env.do(http.MethodGet, "/api/me", "not-a-token", nil)
	expectError(t, status, body, http.StatusUnauthorized, "UNAUTHORIZED")

	status, body = env.do(http.MethodGet, "/api/me", "", nil)
	expectError(t, status, body, http.StatusUnauthorized, "UNAUTHORIZED")

	status, body = env.do(http.MethodGet, "/api/me", resp.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("/api/me with login token: status = %d (body: %s)", status, body)
	}
}

func TestUsersList(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")

	status, body := env.do(http.MethodGet, "/api/users", alice.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("status = %d (body: %s)", status, body)
	}
	resp := decodeBody[struct {
		Users []userDTO `json:"users"`
	}](t, body)
	if len(resp.Users) != 2 {
		t.Fatalf("users = %d, want 2", len(resp.Users))
	}
	if resp.Users[0].ID != bob.ID || resp.Users[1].ID != carol.ID {
		t.Fatalf("users not sorted/excluded correctly: %+v", resp.Users)
	}
	for _, u := range resp.Users {
		if u.Online {
			t.Fatalf("user %s should be offline", u.Username)
		}
	}

	bobConn := env.dial(bob.Token)
	readEventType(t, bobConn, "presence.snapshot")

	status, body = env.do(http.MethodGet, "/api/users", alice.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("status = %d (body: %s)", status, body)
	}
	resp = decodeBody[struct {
		Users []userDTO `json:"users"`
	}](t, body)
	for _, u := range resp.Users {
		if u.ID == bob.ID && !u.Online {
			t.Fatal("bob should be online while connected")
		}
		if u.ID == carol.ID && u.Online {
			t.Fatal("carol should be offline")
		}
	}
}

func TestDMCreateAndReuse(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")

	status, body := env.do(http.MethodPost, "/api/conversations/dm", alice.Token, map[string]any{"userId": bob.ID})
	if status != http.StatusCreated {
		t.Fatalf("first dm: status = %d (body: %s)", status, body)
	}
	first := decodeBody[struct {
		Conversation conversationDTO `json:"conversation"`
	}](t, body).Conversation
	if first.Type != "dm" || first.Name != nil {
		t.Fatalf("unexpected dm shape: %+v", first)
	}
	if len(first.Members) != 2 || first.UnreadCount != 0 || first.LastMessage != nil {
		t.Fatalf("unexpected dm contents: %+v", first)
	}
	if first.CreatedAt != first.UpdatedAt {
		t.Fatalf("empty conversation updatedAt should equal createdAt: %+v", first)
	}
	if !containsID(memberIDs(first.Members), alice.ID) || !containsID(memberIDs(first.Members), bob.ID) {
		t.Fatalf("dm members missing participants: %+v", first.Members)
	}

	status, body = env.do(http.MethodPost, "/api/conversations/dm", alice.Token, map[string]any{"userId": bob.ID})
	if status != http.StatusOK {
		t.Fatalf("second dm: status = %d (body: %s)", status, body)
	}
	second := decodeBody[struct {
		Conversation conversationDTO `json:"conversation"`
	}](t, body).Conversation
	if second.ID != first.ID {
		t.Fatalf("dm not reused: %d != %d", second.ID, first.ID)
	}

	// Reusing from the other side must find the same conversation.
	status, body = env.do(http.MethodPost, "/api/conversations/dm", bob.Token, map[string]any{"userId": alice.ID})
	if status != http.StatusOK {
		t.Fatalf("reverse dm: status = %d (body: %s)", status, body)
	}
	reverse := decodeBody[struct {
		Conversation conversationDTO `json:"conversation"`
	}](t, body).Conversation
	if reverse.ID != first.ID {
		t.Fatalf("reverse dm created a new conversation: %d", reverse.ID)
	}

	status, body = env.do(http.MethodPost, "/api/conversations/dm", alice.Token, map[string]any{"userId": alice.ID})
	expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")

	status, body = env.do(http.MethodPost, "/api/conversations/dm", alice.Token, map[string]any{"userId": 999999})
	expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")

	status, body = env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", first.ID), bob.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("member get: status = %d (body: %s)", status, body)
	}
	status, body = env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", first.ID), carol.Token, nil)
	expectError(t, status, body, http.StatusNotFound, "NOT_FOUND")
}

func memberIDs(users []userDTO) []int64 {
	ids := make([]int64, 0, len(users))
	for _, u := range users {
		ids = append(ids, u.ID)
	}
	return ids
}

func TestGroupCreateAndValidation(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")
	dave := env.register("dave", "Dave")

	invalid := []struct {
		name string
		body map[string]any
	}{
		{"missing name", map[string]any{"memberIds": []int64{bob.ID}}},
		{"blank name", map[string]any{"name": "   ", "memberIds": []int64{bob.ID}}},
		{"long name", map[string]any{"name": strings.Repeat("群", 31), "memberIds": []int64{bob.ID}}},
		{"empty members", map[string]any{"name": "Empty", "memberIds": []int64{}}},
		{"null members", map[string]any{"name": "Null", "memberIds": nil}},
		{"creator only", map[string]any{"name": "Solo", "memberIds": []int64{alice.ID}}},
		{"unknown member", map[string]any{"name": "Ghost", "memberIds": []int64{999999}}},
		{"negative member", map[string]any{"name": "Neg", "memberIds": []int64{-1}}},
		{"duplicate members", map[string]any{"name": "Dup", "memberIds": []int64{bob.ID, bob.ID}}},
	}
	for _, tc := range invalid {
		t.Run(tc.name, func(t *testing.T) {
			status, body := env.do(http.MethodPost, "/api/conversations/group", alice.Token, tc.body)
			expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
		})
	}

	status, body := env.do(http.MethodPost, "/api/conversations/group", alice.Token, map[string]any{
		"name":      "  项目讨论  ",
		"memberIds": []int64{bob.ID, carol.ID},
	})
	if status != http.StatusCreated {
		t.Fatalf("create group: status = %d (body: %s)", status, body)
	}
	conv := decodeBody[struct {
		Conversation conversationDTO `json:"conversation"`
	}](t, body).Conversation
	if conv.Type != "group" || conv.Name == nil || *conv.Name != "项目讨论" {
		t.Fatalf("unexpected group shape: %+v", conv)
	}
	ids := memberIDs(conv.Members)
	if len(ids) != 3 || !containsID(ids, alice.ID) || !containsID(ids, bob.ID) || !containsID(ids, carol.ID) {
		t.Fatalf("unexpected group members: %+v", ids)
	}
	if conv.UnreadCount != 0 || conv.LastMessage != nil {
		t.Fatalf("new group should be empty: %+v", conv)
	}

	status, body = env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", conv.ID), bob.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("member get group: status = %d (body: %s)", status, body)
	}
	status, body = env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", conv.ID), dave.Token, nil)
	expectError(t, status, body, http.StatusNotFound, "NOT_FOUND")
}

func TestMessagesPaginationReadAndUnread(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")

	convID := env.createDM(alice.Token, bob.ID)
	aliceConn := env.dial(alice.Token)
	bobConn := env.dial(bob.Token)
	readEventType(t, aliceConn, "presence.snapshot")
	readEventType(t, bobConn, "presence.snapshot")

	sent := make([]messageDTO, 0, 5)
	for i := 1; i <= 5; i++ {
		content := fmt.Sprintf("m%d", i)
		msg := sendMessage(t, aliceConn, bobConn, convID, content, fmt.Sprintf("client-%d", i))
		if msg.ConversationID != convID || msg.SenderID != alice.ID || msg.SenderNickname != "Alice" || msg.Type != "text" {
			t.Fatalf("unexpected message payload: %+v", msg)
		}
		sent = append(sent, msg)
	}
	for i := 1; i < len(sent); i++ {
		if sent[i-1].ID >= sent[i].ID {
			t.Fatalf("message ids not strictly increasing: %+v", sent)
		}
	}

	all, hasMore, status, raw := env.messages(bob.Token, convID, "")
	if status != http.StatusOK || hasMore || len(all) != 5 {
		t.Fatalf("default page: status=%d hasMore=%v len=%d body=%s", status, hasMore, len(all), raw)
	}
	for i := range all {
		if all[i].ID != sent[i].ID || all[i].Content != sent[i].Content {
			t.Fatalf("page message %d = %+v, want %+v", i, all[i], sent[i])
		}
	}

	page, hasMore, status, raw := env.messages(bob.Token, convID, "limit=2")
	if status != http.StatusOK || !hasMore || len(page) != 2 {
		t.Fatalf("limit=2: status=%d hasMore=%v len=%d body=%s", status, hasMore, len(page), raw)
	}
	if page[0].ID != sent[3].ID || page[1].ID != sent[4].ID {
		t.Fatalf("limit=2 returned %+v, want last two", page)
	}

	page, hasMore, status, raw = env.messages(bob.Token, convID, fmt.Sprintf("limit=2&beforeId=%d", sent[3].ID))
	if status != http.StatusOK || !hasMore || len(page) != 2 || page[0].ID != sent[1].ID || page[1].ID != sent[2].ID {
		t.Fatalf("beforeId page: status=%d hasMore=%v page=%+v body=%s", status, hasMore, page, raw)
	}

	page, hasMore, status, raw = env.messages(bob.Token, convID, fmt.Sprintf("limit=2&beforeId=%d", sent[1].ID))
	if status != http.StatusOK || hasMore || len(page) != 1 || page[0].ID != sent[0].ID {
		t.Fatalf("last page: status=%d hasMore=%v page=%+v body=%s", status, hasMore, page, raw)
	}

	for _, badQuery := range []string{"limit=0", "limit=101", "limit=abc", "beforeId=abc", "beforeId=0"} {
		status, body := env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d/messages?%s", convID, badQuery), bob.Token, nil)
		expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
	}
	status, body := env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d/messages", convID), carol.Token, nil)
	expectError(t, status, body, http.StatusNotFound, "NOT_FOUND")

	// unread: every message came from alice, so bob sees 5 and alice sees 0.
	convs := env.listConversations(bob.Token)
	if len(convs) != 1 || convs[0].ID != convID || convs[0].UnreadCount != 5 {
		t.Fatalf("bob unread = %+v, want 5", convs)
	}
	if convs[0].LastMessage == nil || convs[0].LastMessage.ID != sent[4].ID {
		t.Fatalf("bob lastMessage = %+v, want %d", convs[0].LastMessage, sent[4].ID)
	}
	aliceConvs := env.listConversations(alice.Token)
	if len(aliceConvs) != 1 || aliceConvs[0].UnreadCount != 0 {
		t.Fatalf("alice unread = %+v, want 0", aliceConvs)
	}

	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), bob.Token, map[string]any{"messageId": sent[2].ID})
	if status != http.StatusNoContent || len(body) != 0 {
		t.Fatalf("mark read: status=%d body=%q", status, body)
	}
	if got := env.listConversations(bob.Token)[0].UnreadCount; got != 2 {
		t.Fatalf("unread after reading m3 = %d, want 2", got)
	}

	// max() semantics: reading an older message must not move the cursor back.
	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), bob.Token, map[string]any{"messageId": sent[0].ID})
	if status != http.StatusNoContent {
		t.Fatalf("mark read older: status=%d body=%s", status, body)
	}
	if got := env.listConversations(bob.Token)[0].UnreadCount; got != 2 {
		t.Fatalf("unread moved backwards: %d", got)
	}

	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), bob.Token, map[string]any{"messageId": 999999})
	expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), bob.Token, map[string]any{"messageId": 0})
	expectError(t, status, body, http.StatusBadRequest, "INVALID_REQUEST")
	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), carol.Token, map[string]any{"messageId": sent[4].ID})
	expectError(t, status, body, http.StatusNotFound, "NOT_FOUND")

	status, body = env.do(http.MethodPost, fmt.Sprintf("/api/conversations/%d/read", convID), bob.Token, map[string]any{"messageId": sent[4].ID})
	if status != http.StatusNoContent {
		t.Fatalf("mark read latest: status=%d body=%s", status, body)
	}
	if got := env.listConversations(bob.Token)[0].UnreadCount; got != 0 {
		t.Fatalf("unread after reading latest = %d, want 0", got)
	}
}

func TestMessageClientIDPersistence(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	convID := env.createDM(alice.Token, bob.ID)

	aliceConn := env.dial(alice.Token)
	bobConn := env.dial(bob.Token)
	readEventType(t, aliceConn, "presence.snapshot")
	readEventType(t, bobConn, "presence.snapshot")

	// Identical content with distinct clientIds must remain two separate rows.
	first := sendMessage(t, aliceConn, bobConn, convID, "same text", "client-a")
	second := sendMessage(t, aliceConn, bobConn, convID, "same text", "client-b")
	if first.ID == second.ID {
		t.Fatalf("identical content reused message id %d", first.ID)
	}

	history, hasMore, status, raw := env.messages(bob.Token, convID, "")
	if status != http.StatusOK || hasMore || len(history) != 2 {
		t.Fatalf("history: status=%d hasMore=%v len=%d body=%s", status, hasMore, len(history), raw)
	}
	if history[0].ID != first.ID || history[1].ID != second.ID {
		t.Fatalf("history ids = %d,%d, want %d,%d", history[0].ID, history[1].ID, first.ID, second.ID)
	}
	for i, want := range []string{"client-a", "client-b"} {
		if history[i].ClientID == nil || *history[i].ClientID != want {
			t.Fatalf("history[%d].clientId = %v, want %q", i, history[i].ClientID, want)
		}
	}

	conv := env.getConversation(alice.Token, convID)
	if conv.LastMessage == nil || conv.LastMessage.ClientID == nil || *conv.LastMessage.ClientID != "client-b" {
		t.Fatalf("conversation lastMessage.clientId = %+v, want client-b", conv.LastMessage)
	}
	convs := env.listConversations(alice.Token)
	if len(convs) != 1 || convs[0].LastMessage == nil || convs[0].LastMessage.ClientID == nil || *convs[0].LastMessage.ClientID != "client-b" {
		t.Fatalf("conversation list lastMessage = %+v, want clientId client-b", convs)
	}
}

func TestLegacyMessageClientIDSerializesAsNull(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	convID := env.createDM(alice.Token, bob.ID)

	// Simulate a row written before v1.1 (client_id NULL).
	if _, err := env.store.InsertMessage(context.Background(), convID, alice.ID, "legacy", "", model.Now()); err != nil {
		t.Fatalf("insert legacy message: %v", err)
	}

	status, body := env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d/messages", convID), bob.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("history: status = %d (body: %s)", status, body)
	}
	if !strings.Contains(string(body), `"clientId":null`) {
		t.Fatalf("history should serialize null clientId: %s", body)
	}
	history := decodeBody[struct {
		Messages []messageDTO `json:"messages"`
	}](t, body)
	if len(history.Messages) != 1 {
		t.Fatalf("history length = %d, want 1", len(history.Messages))
	}
	if history.Messages[0].ClientID != nil {
		t.Fatalf("legacy message clientId = %v, want null", history.Messages[0].ClientID)
	}

	status, body = env.do(http.MethodGet, fmt.Sprintf("/api/conversations/%d", convID), bob.Token, nil)
	if status != http.StatusOK {
		t.Fatalf("conversation: status = %d (body: %s)", status, body)
	}
	if !strings.Contains(string(body), `"clientId":null`) {
		t.Fatalf("conversation lastMessage should serialize null clientId: %s", body)
	}
}

func TestMessageClientIDMigrationFromLegacySchema(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.db")
	dsnPath := filepath.ToSlash(path)
	if !strings.HasPrefix(dsnPath, "/") {
		dsnPath = "/" + dsnPath
	}
	dsn := (&url.URL{Scheme: "file", Path: dsnPath}).String()

	legacy, err := sql.Open("sqlite", dsn)
	if err != nil {
		t.Fatalf("open legacy db: %v", err)
	}
	legacy.SetMaxOpenConns(1)
	legacySchema := []string{
		`CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE COLLATE NOCASE, password_hash TEXT NOT NULL, nickname TEXT NOT NULL, avatar_color TEXT NOT NULL, created_at TEXT NOT NULL)`,
		`CREATE TABLE conversations (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL CHECK (type IN ('dm', 'group')), name TEXT, dm_key TEXT UNIQUE, created_by INTEGER NOT NULL REFERENCES users(id), created_at TEXT NOT NULL)`,
		`CREATE TABLE conversation_members (conversation_id INTEGER NOT NULL REFERENCES conversations(id), user_id INTEGER NOT NULL REFERENCES users(id), joined_at TEXT NOT NULL, last_read_message_id INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (conversation_id, user_id))`,
		`CREATE TABLE messages (id INTEGER PRIMARY KEY AUTOINCREMENT, conversation_id INTEGER NOT NULL REFERENCES conversations(id), sender_id INTEGER NOT NULL REFERENCES users(id), type TEXT NOT NULL DEFAULT 'text', content TEXT NOT NULL, created_at TEXT NOT NULL)`,
	}
	now := model.Now()
	for _, stmt := range legacySchema {
		if _, err := legacy.Exec(stmt); err != nil {
			t.Fatalf("create legacy schema: %v", err)
		}
	}
	seed := []struct {
		query string
		args  []any
	}{
		{`INSERT INTO users (id, username, password_hash, nickname, avatar_color, created_at) VALUES (1, 'alice', 'x', 'Alice', '#000000', ?)`, []any{now}},
		{`INSERT INTO conversations (id, type, name, dm_key, created_by, created_at) VALUES (1, 'dm', NULL, '1:2', 1, ?)`, []any{now}},
		{`INSERT INTO conversation_members (conversation_id, user_id, joined_at, last_read_message_id) VALUES (1, 1, ?, 0)`, []any{now}},
		{`INSERT INTO messages (id, conversation_id, sender_id, type, content, created_at) VALUES (1, 1, 1, 'text', 'legacy', ?)`, []any{now}},
	}
	for _, insert := range seed {
		if _, err := legacy.Exec(insert.query, insert.args...); err != nil {
			t.Fatalf("seed legacy db: %v", err)
		}
	}
	if err := legacy.Close(); err != nil {
		t.Fatalf("close legacy db: %v", err)
	}

	st, err := store.Open(path)
	if err != nil {
		t.Fatalf("open migrated store: %v", err)
	}
	ctx := context.Background()
	page, hasMore, err := st.MessagesPage(ctx, 1, 0, 30)
	if err != nil || hasMore || len(page) != 1 {
		t.Fatalf("legacy page: err=%v hasMore=%v len=%d", err, hasMore, len(page))
	}
	if page[0].Content != "legacy" || page[0].ClientID != nil {
		t.Fatalf("legacy message = %+v, want content legacy and null clientId", page[0])
	}

	if _, err := st.InsertMessage(ctx, 1, 1, "new", "migration-client", model.Now()); err != nil {
		t.Fatalf("insert after migration: %v", err)
	}
	page, _, err = st.MessagesPage(ctx, 1, 0, 30)
	if err != nil || len(page) != 2 {
		t.Fatalf("post-migration page: err=%v len=%d", err, len(page))
	}
	if page[1].ClientID == nil || *page[1].ClientID != "migration-client" {
		t.Fatalf("post-migration clientId = %v, want migration-client", page[1].ClientID)
	}
	conv, err := st.ConversationView(ctx, 1, 1)
	if err != nil {
		t.Fatalf("conversation view after migration: %v", err)
	}
	if conv.LastMessage == nil || conv.LastMessage.ClientID == nil || *conv.LastMessage.ClientID != "migration-client" {
		t.Fatalf("lastMessage after migration = %+v", conv.LastMessage)
	}
	if err := st.Close(); err != nil {
		t.Fatalf("close migrated store: %v", err)
	}

	// Reopening must be a no-op migration and keep the data readable.
	reopened, err := store.Open(path)
	if err != nil {
		t.Fatalf("reopen migrated store: %v", err)
	}
	defer reopened.Close()
	page, _, err = reopened.MessagesPage(context.Background(), 1, 0, 30)
	if err != nil || len(page) != 2 {
		t.Fatalf("reopened page: err=%v len=%d", err, len(page))
	}
	if page[0].ClientID != nil || page[1].ClientID == nil || *page[1].ClientID != "migration-client" {
		t.Fatalf("reopened clientIds = %v, %v", page[0].ClientID, page[1].ClientID)
	}
}

func TestMessageSendIdempotentSameClientID(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	convID := env.createDM(alice.Token, bob.ID)

	aliceConn := env.dial(alice.Token)
	bobConn := env.dial(bob.Token)
	readEventType(t, aliceConn, "presence.snapshot")
	readEventType(t, bobConn, "presence.snapshot")

	send := func() {
		writeEvent(t, aliceConn, map[string]any{
			"type": "message.send", "clientId": "dup-client", "conversationId": convID, "content": "hello once",
		})
	}

	send()
	firstSender := readEventType(t, aliceConn, "message.new")
	firstReceiver := readEventType(t, bobConn, "message.new")
	first := messageFromEvent(t, firstSender)
	if got := messageFromEvent(t, firstReceiver); got.ID != first.ID {
		t.Fatalf("receiver id = %d, want %d", got.ID, first.ID)
	}

	// A second sender connection must also receive the idempotent confirmation.
	aliceConn2 := env.dial(alice.Token)
	readEventType(t, aliceConn2, "presence.snapshot")

	// Retry with the same clientId: same message is returned to the sender only.
	send()
	secondSender := readEventType(t, aliceConn, "message.new")
	secondSender2 := readEventType(t, aliceConn2, "message.new")
	second := messageFromEvent(t, secondSender)
	second2 := messageFromEvent(t, secondSender2)
	if second.ID != first.ID || second2.ID != first.ID {
		t.Fatalf("duplicate send ids = %d,%d, want %d", second.ID, second2.ID, first.ID)
	}
	events := map[string]map[string]any{"first": firstSender, "second": secondSender, "second-connection": secondSender2}
	for name, event := range events {
		if event["clientId"] != "dup-client" {
			t.Fatalf("%s top-level clientId = %v", name, event["clientId"])
		}
		msg := messageFromEvent(t, event)
		if msg.ClientID == nil || *msg.ClientID != "dup-client" {
			t.Fatalf("%s message.clientId = %v", name, msg.ClientID)
		}
	}

	// Other members must not receive the duplicate broadcast. Bob's next frame
	// after the retry must be the marker message he sends below.
	writeEvent(t, bobConn, map[string]any{
		"type": "message.send", "clientId": "bob-after", "conversationId": convID, "content": "after",
	})
	readEventType(t, aliceConn, "message.new")
	bobNext := readEvent(t, bobConn)
	if bobNext["type"] != "message.new" {
		t.Fatalf("bob next event = %v, want message.new", bobNext["type"])
	}
	marker := messageFromEvent(t, bobNext)
	if marker.Content != "after" {
		t.Fatalf("bob received an unexpected message: %+v", marker)
	}

	history, hasMore, status, raw := env.messages(alice.Token, convID, "")
	if status != http.StatusOK || hasMore || len(history) != 2 {
		t.Fatalf("history: status=%d hasMore=%v len=%d body=%s", status, hasMore, len(history), raw)
	}
	if history[0].ID != first.ID || history[1].ID != marker.ID {
		t.Fatalf("history ids = %d,%d, want %d,%d", history[0].ID, history[1].ID, first.ID, marker.ID)
	}
}

func TestMessageSendSameClientIDDifferentSenders(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	convID := env.createDM(alice.Token, bob.ID)

	aliceConn := env.dial(alice.Token)
	bobConn := env.dial(bob.Token)
	readEventType(t, aliceConn, "presence.snapshot")
	readEventType(t, bobConn, "presence.snapshot")

	fromAlice := sendMessage(t, aliceConn, bobConn, convID, "same content", "shared-key")
	fromBob := sendMessage(t, bobConn, aliceConn, convID, "same content", "shared-key")
	if fromAlice.ID == fromBob.ID {
		t.Fatalf("different senders reused message id %d", fromAlice.ID)
	}

	history, _, status, raw := env.messages(alice.Token, convID, "")
	if status != http.StatusOK || len(history) != 2 {
		t.Fatalf("history: status=%d len=%d body=%s", status, len(history), raw)
	}
	if history[0].SenderID != alice.ID || history[1].SenderID != bob.ID {
		t.Fatalf("history senders = %d,%d", history[0].SenderID, history[1].SenderID)
	}
	for _, msg := range history {
		if msg.ClientID == nil || *msg.ClientID != "shared-key" {
			t.Fatalf("history clientId = %v", msg.ClientID)
		}
	}
}

func TestMessageSendClientIDAcrossConversationsRejected(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")
	convAB := env.createDM(alice.Token, bob.ID)
	convAC := env.createDM(alice.Token, carol.ID)

	aliceConn := env.dial(alice.Token)
	readEventType(t, aliceConn, "presence.snapshot")

	writeEvent(t, aliceConn, map[string]any{
		"type": "message.send", "clientId": "cross-key", "conversationId": convAB, "content": "first",
	})
	readEventType(t, aliceConn, "message.new")

	writeEvent(t, aliceConn, map[string]any{
		"type": "message.send", "clientId": "cross-key", "conversationId": convAC, "content": "second",
	})
	errEvent := readEvent(t, aliceConn)
	if errEvent["type"] != "error" || errEvent["code"] != "INVALID_REQUEST" || errEvent["clientId"] != "cross-key" {
		t.Fatalf("cross-conversation error = %+v", errEvent)
	}

	abMessages, _, _, _ := env.messages(alice.Token, convAB, "")
	if len(abMessages) != 1 {
		t.Fatalf("conversation AB messages = %d, want 1", len(abMessages))
	}
	acMessages, _, _, _ := env.messages(alice.Token, convAC, "")
	if len(acMessages) != 0 {
		t.Fatalf("conversation AC messages = %d, want 0", len(acMessages))
	}
}

func TestConversationListOrdering(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")

	aliceConn := env.dial(alice.Token)
	readEventType(t, aliceConn, "presence.snapshot")

	bobConv := env.createDM(alice.Token, bob.ID)
	time.Sleep(5 * time.Millisecond)
	carolConv := env.createDM(alice.Token, carol.ID)
	time.Sleep(5 * time.Millisecond)

	writeEvent(t, aliceConn, map[string]any{
		"type":           "message.send",
		"clientId":       "order-1",
		"conversationId": carolConv,
		"content":        "hi carol",
	})
	readEventType(t, aliceConn, "message.new")

	convs := env.listConversations(alice.Token)
	if len(convs) != 2 {
		t.Fatalf("conversations = %d, want 2", len(convs))
	}
	if convs[0].ID != carolConv {
		t.Fatalf("most recent conversation = %d, want %d", convs[0].ID, carolConv)
	}
	if convs[0].LastMessage == nil || convs[0].LastMessage.Content != "hi carol" {
		t.Fatalf("lastMessage = %+v", convs[0].LastMessage)
	}
	if convs[1].ID != bobConv || convs[1].LastMessage != nil {
		t.Fatalf("second conversation = %+v", convs[1])
	}
	if convs[0].UpdatedAt < convs[1].UpdatedAt {
		t.Fatalf("conversations not sorted by updatedAt desc: %+v", convs)
	}

	bobConvs := env.listConversations(bob.Token)
	if len(bobConvs) != 1 || bobConvs[0].ID != bobConv {
		t.Fatalf("bob conversations = %+v", bobConvs)
	}
}

func TestWebSocketRealtimeAndPresence(t *testing.T) {
	env := newTestEnv(t)
	alice := env.register("alice", "Alice")
	bob := env.register("bob", "Bob")
	carol := env.register("carol", "Carol")

	aliceConn := env.dial(alice.Token)
	snapshot := readEvent(t, aliceConn)
	if snapshot["type"] != "presence.snapshot" {
		t.Fatalf("first event = %v, want presence.snapshot", snapshot["type"])
	}
	ids := userIDsFromSnapshot(t, snapshot)
	if len(ids) != 1 || ids[0] != alice.ID {
		t.Fatalf("alice snapshot = %v, want [%d]", ids, alice.ID)
	}
	if !env.hub.IsOnline(alice.ID) {
		t.Fatal("alice should be online after connecting")
	}

	bobConn := env.dial(bob.Token)
	bobSnapshot := readEvent(t, bobConn)
	if bobSnapshot["type"] != "presence.snapshot" {
		t.Fatalf("bob first event = %v", bobSnapshot["type"])
	}
	bobIDs := userIDsFromSnapshot(t, bobSnapshot)
	if len(bobIDs) != 2 || !containsID(bobIDs, alice.ID) || !containsID(bobIDs, bob.ID) {
		t.Fatalf("bob snapshot = %v", bobIDs)
	}

	bobOnline := readEvent(t, aliceConn)
	if bobOnline["type"] != "presence.changed" || int64(bobOnline["userId"].(float64)) != bob.ID || bobOnline["online"] != true {
		t.Fatalf("alice presence event = %+v", bobOnline)
	}

	convID := env.createDM(alice.Token, bob.ID)
	msg := sendMessage(t, aliceConn, bobConn, convID, "hello bob", "client-abc")
	if msg.SenderID != alice.ID || msg.SenderNickname != "Alice" || msg.SenderAvatarColor != alice.AvatarColor {
		t.Fatalf("unexpected message: %+v", msg)
	}
	// clientId must be echoed verbatim, without trimming.
	sendMessage(t, aliceConn, bobConn, convID, "verbatim id", " cid-with-spaces ")

	writeEvent(t, aliceConn, map[string]any{"type": "ping"})
	if pong := readEventType(t, aliceConn, "pong"); pong["type"] != "pong" {
		t.Fatalf("expected pong, got %+v", pong)
	}

	writeEvent(t, aliceConn, map[string]any{"type": "does.not.exist", "clientId": "cid-x"})
	errEvent := readEvent(t, aliceConn)
	if errEvent["type"] != "error" || errEvent["code"] != "INVALID_REQUEST" || errEvent["message"] != "unknown event" || errEvent["clientId"] != "cid-x" {
		t.Fatalf("unknown event error = %+v", errEvent)
	}

	writeEvent(t, aliceConn, map[string]any{
		"type": "message.send", "clientId": "client-empty", "conversationId": convID, "content": "   ",
	})
	errEvent = readEvent(t, aliceConn)
	if errEvent["type"] != "error" || errEvent["code"] != "INVALID_REQUEST" || errEvent["clientId"] != "client-empty" {
		t.Fatalf("empty content error = %+v", errEvent)
	}

	writeEvent(t, aliceConn, map[string]any{
		"type": "message.send", "clientId": "", "conversationId": convID, "content": "no client id",
	})
	errEvent = readEvent(t, aliceConn)
	if errEvent["type"] != "error" || errEvent["code"] != "INVALID_REQUEST" {
		t.Fatalf("missing clientId error = %+v", errEvent)
	}
	if _, ok := errEvent["clientId"]; ok {
		t.Fatalf("invalid clientId should not be echoed: %+v", errEvent)
	}

	bobCarolConv := env.createDM(bob.Token, carol.ID)
	writeEvent(t, aliceConn, map[string]any{
		"type": "message.send", "clientId": "client-forbidden", "conversationId": bobCarolConv, "content": "nope",
	})
	errEvent = readEvent(t, aliceConn)
	if errEvent["type"] != "error" || errEvent["code"] != "NOT_FOUND" || errEvent["clientId"] != "client-forbidden" {
		t.Fatalf("non-member send error = %+v", errEvent)
	}

	// The connection survives errors.
	writeEvent(t, aliceConn, map[string]any{"type": "ping"})
	readEventType(t, aliceConn, "pong")

	// Multiple connections: only the last disconnect marks the user offline.
	bobConn2 := env.dial(bob.Token)
	readEventType(t, bobConn2, "presence.snapshot")
	if got := env.hub.Connections(bob.ID); got != 2 {
		t.Fatalf("bob connections = %d, want 2", got)
	}

	bobConn.Close()
	waitFor(t, 3*time.Second, func() bool { return env.hub.Connections(bob.ID) == 1 })
	if !env.hub.IsOnline(bob.ID) {
		t.Fatal("bob should still be online with one connection left")
	}

	bobConn2.Close()
	waitFor(t, 3*time.Second, func() bool { return env.hub.Connections(bob.ID) == 0 })
	offline := readEventType(t, aliceConn, "presence.changed")
	if int64(offline["userId"].(float64)) != bob.ID || offline["online"] != false {
		t.Fatalf("offline presence event = %+v", offline)
	}
}

func TestWebSocketUnauthorized(t *testing.T) {
	env := newTestEnv(t)

	for _, token := range []string{"", "bogus-token"} {
		path := env.wsURL + "/ws"
		if token != "" {
			path += "?token=" + url.QueryEscape(token)
		}
		conn, _, err := websocket.DefaultDialer.Dial(path, nil)
		if err != nil {
			t.Fatalf("dial %q: %v", token, err)
		}
		t.Cleanup(func() { _ = conn.Close() })

		_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		_, _, readErr := conn.ReadMessage()
		var closeErr *websocket.CloseError
		if !errors.As(readErr, &closeErr) {
			t.Fatalf("token %q: read error = %v, want close error", token, readErr)
		}
		if closeErr.Code != 4001 || closeErr.Text != "unauthorized" {
			t.Fatalf("token %q: close = %d %q, want 4001 unauthorized", token, closeErr.Code, closeErr.Text)
		}
	}

	if ids := env.hub.OnlineUserIDs(); len(ids) != 0 {
		t.Fatalf("online users after unauthorized connections = %v", ids)
	}
}

func TestLoginRateLimit(t *testing.T) {
	env := newTestEnv(t)
	env.register("alice", "Alice")

	for i := 0; i < 20; i++ {
		status, body := env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
			"username": "ghost",
			"password": "123456",
		})
		if status != http.StatusUnauthorized || apiErrorCode(t, body) != "INVALID_CREDENTIALS" {
			t.Fatalf("attempt %d: status = %d (body: %s)", i+1, status, body)
		}
	}
	status, body := env.do(http.MethodPost, "/api/auth/login", "", map[string]any{
		"username": "ghost",
		"password": "123456",
	})
	expectError(t, status, body, http.StatusTooManyRequests, "RATE_LIMITED")
}
