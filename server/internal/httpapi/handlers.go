package httpapi

import (
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"mini-chat/server/internal/auth"
	"mini-chat/server/internal/model"
	"mini-chat/server/internal/store"
)

var usernamePattern = regexp.MustCompile(`^[A-Za-z0-9_]{3,20}$`)

// ------------------------------------------------------------------ DTOs

type authResponse struct {
	Token string           `json:"token"`
	User  model.UserPublic `json:"user"`
}

type userResponse struct {
	User model.UserPublic `json:"user"`
}

type usersResponse struct {
	Users []model.UserPublic `json:"users"`
}

type conversationResponse struct {
	Conversation *model.Conversation `json:"conversation"`
}

type conversationsResponse struct {
	Conversations []*model.Conversation `json:"conversations"`
}

type messagesResponse struct {
	Messages []model.Message `json:"messages"`
	HasMore  bool            `json:"hasMore"`
}

// ------------------------------------------------------------------ auth

func (s *Server) handleRegister(w http.ResponseWriter, r *http.Request) {
	if !s.regLimit.allow(clientIP(r)) {
		writeError(w, http.StatusTooManyRequests, "RATE_LIMITED", "too many requests, try again later")
		return
	}
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
		Nickname string `json:"nickname"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid request body")
		return
	}

	username := strings.TrimSpace(req.Username)
	nickname := strings.TrimSpace(req.Nickname)
	if !usernamePattern.MatchString(username) {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "username must be 3-20 characters of letters, digits or underscore")
		return
	}
	if !validPassword(req.Password) {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "password must be 6-64 characters")
		return
	}
	if !validNickname(nickname) {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "nickname must be 1-20 characters")
		return
	}

	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	user, err := s.store.CreateUser(r.Context(), username, hash, nickname, auth.AvatarColor(username), model.Now())
	if err != nil {
		if errors.Is(err, store.ErrUsernameTaken) {
			writeError(w, http.StatusConflict, "USERNAME_TAKEN", "username already exists")
			return
		}
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	token, err := s.tokens.Issue(user.ID, user.Username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	public := user.Public()
	public.Online = false
	writeJSON(w, http.StatusCreated, authResponse{Token: token, User: public})
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	if !s.loginLimit.allow(clientIP(r)) {
		writeError(w, http.StatusTooManyRequests, "RATE_LIMITED", "too many requests, try again later")
		return
	}
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid request body")
		return
	}
	username := strings.TrimSpace(req.Username)
	if username == "" || req.Password == "" {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "username and password are required")
		return
	}

	user, err := s.store.UserByUsername(r.Context(), username)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	if err != nil || !auth.CheckPassword(user.PasswordHash, req.Password) {
		writeError(w, http.StatusUnauthorized, "INVALID_CREDENTIALS", "invalid username or password")
		return
	}
	token, err := s.tokens.Issue(user.ID, user.Username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	public := user.Public()
	public.Online = s.hub.IsOnline(user.ID)
	writeJSON(w, http.StatusOK, authResponse{Token: token, User: public})
}

func (s *Server) handleMe(w http.ResponseWriter, r *http.Request, user *model.User) {
	public := user.Public()
	public.Online = s.hub.IsOnline(user.ID)
	writeJSON(w, http.StatusOK, userResponse{User: public})
}

// ------------------------------------------------------------------ users

func (s *Server) handleUsers(w http.ResponseWriter, r *http.Request, user *model.User) {
	users, err := s.store.ListOtherUsers(r.Context(), user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	s.fillOnline(users)
	writeJSON(w, http.StatusOK, usersResponse{Users: users})
}

// ------------------------------------------------------------------ conversations

func (s *Server) handleListConversations(w http.ResponseWriter, r *http.Request, user *model.User) {
	conversations, err := s.store.ListConversationViews(r.Context(), user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	for _, conv := range conversations {
		s.fillConversationOnline(conv)
	}
	writeJSON(w, http.StatusOK, conversationsResponse{Conversations: conversations})
}

func (s *Server) handleGetConversation(w http.ResponseWriter, r *http.Request, user *model.User) {
	convID, ok := parsePathID(w, r)
	if !ok {
		return
	}
	conv, err := s.store.ConversationView(r.Context(), convID, user.ID)
	if err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusNotFound, "NOT_FOUND", "conversation not found")
			return
		}
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	s.fillConversationOnline(conv)
	writeJSON(w, http.StatusOK, conversationResponse{Conversation: conv})
}

func (s *Server) handleCreateDM(w http.ResponseWriter, r *http.Request, user *model.User) {
	var req struct {
		UserID int64 `json:"userId"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid request body")
		return
	}
	if req.UserID <= 0 || req.UserID == user.ID {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid userId")
		return
	}
	if _, err := s.store.UserByID(r.Context(), req.UserID); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid userId")
			return
		}
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}

	convID, created, err := s.store.CreateOrGetDM(r.Context(), user.ID, req.UserID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	conv, err := s.store.ConversationView(r.Context(), convID, user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	s.fillConversationOnline(conv)
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	writeJSON(w, status, conversationResponse{Conversation: conv})
}

func (s *Server) handleCreateGroup(w http.ResponseWriter, r *http.Request, user *model.User) {
	var req struct {
		Name      string  `json:"name"`
		MemberIDs []int64 `json:"memberIds"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid request body")
		return
	}
	name := strings.TrimSpace(req.Name)
	if !validGroupName(name) {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "name must be 1-30 characters")
		return
	}

	seen := make(map[int64]bool, len(req.MemberIDs))
	memberIDs := make([]int64, 0, len(req.MemberIDs))
	for _, id := range req.MemberIDs {
		if id <= 0 {
			writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "invalid member id")
			return
		}
		if seen[id] {
			writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "duplicate member id")
			return
		}
		seen[id] = true
		if id == user.ID {
			continue
		}
		memberIDs = append(memberIDs, id)
	}
	if len(memberIDs) == 0 {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "at least one other member is required")
		return
	}
	ok, err := s.store.UsersExist(r.Context(), memberIDs)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	if !ok {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "one or more member ids do not exist")
		return
	}

	allMembers := append([]int64{user.ID}, memberIDs...)
	convID, err := s.store.CreateGroup(r.Context(), name, user.ID, allMembers)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	conv, err := s.store.ConversationView(r.Context(), convID, user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	s.fillConversationOnline(conv)
	writeJSON(w, http.StatusCreated, conversationResponse{Conversation: conv})
}

// ------------------------------------------------------------------ messages

func (s *Server) handleListMessages(w http.ResponseWriter, r *http.Request, user *model.User) {
	convID, ok := parsePathID(w, r)
	if !ok {
		return
	}
	member, err := s.store.IsMember(r.Context(), convID, user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	if !member {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "conversation not found")
		return
	}

	query := r.URL.Query()
	var beforeID int64
	if raw := strings.TrimSpace(query.Get("beforeId")); raw != "" {
		parsed, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || parsed <= 0 {
			writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "beforeId must be a positive integer")
			return
		}
		beforeID = parsed
	}
	limit := 30
	if raw := strings.TrimSpace(query.Get("limit")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil || parsed < 1 || parsed > 100 {
			writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "limit must be between 1 and 100")
			return
		}
		limit = parsed
	}

	messages, hasMore, err := s.store.MessagesPage(r.Context(), convID, beforeID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	writeJSON(w, http.StatusOK, messagesResponse{Messages: messages, HasMore: hasMore})
}

func (s *Server) handleMarkRead(w http.ResponseWriter, r *http.Request, user *model.User) {
	convID, ok := parsePathID(w, r)
	if !ok {
		return
	}
	member, err := s.store.IsMember(r.Context(), convID, user.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	if !member {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "conversation not found")
		return
	}
	var req struct {
		MessageID int64 `json:"messageId"`
	}
	if err := decodeJSON(w, r, &req); err != nil || req.MessageID <= 0 {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "messageId must be a positive integer")
		return
	}
	msgConvID, found, err := s.store.MessageConversationID(r.Context(), req.MessageID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	if !found || msgConvID != convID {
		writeError(w, http.StatusBadRequest, "INVALID_REQUEST", "message does not belong to this conversation")
		return
	}
	if err := s.store.MarkRead(r.Context(), convID, user.ID, req.MessageID); err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// ------------------------------------------------------------------ validation

func parsePathID(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "conversation not found")
		return 0, false
	}
	return id, true
}

func validPassword(password string) bool {
	n := utf8.RuneCountInString(password)
	return n >= 6 && n <= 64
}

func validNickname(nickname string) bool {
	n := utf8.RuneCountInString(nickname)
	return n >= 1 && n <= 20
}

func validGroupName(name string) bool {
	n := utf8.RuneCountInString(name)
	return n >= 1 && n <= 30
}
