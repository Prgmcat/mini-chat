package httpapi

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"strings"
	"unicode/utf8"

	"mini-chat/server/internal/model"
	"mini-chat/server/internal/realtime"
)

const (
	wsCloseUnauthorized = 4001
	maxClientIDLength   = 64
	maxContentLength    = 2000
)

type wsInbound struct {
	Type           string `json:"type"`
	ClientID       string `json:"clientId"`
	ConversationID int64  `json:"conversationId"`
	Content        string `json:"content"`
}

type presenceSnapshot struct {
	Type    string  `json:"type"`
	UserIDs []int64 `json:"userIds"`
}

type presenceChanged struct {
	Type   string `json:"type"`
	UserID int64  `json:"userId"`
	Online bool   `json:"online"`
}

type messageNew struct {
	Type     string        `json:"type"`
	ClientID string        `json:"clientId"`
	Message  model.Message `json:"message"`
}

type pongEvent struct {
	Type string `json:"type"`
}

type wsErrorEvent struct {
	Type     string `json:"type"`
	Code     string `json:"code"`
	Message  string `json:"message"`
	ClientID string `json:"clientId,omitempty"`
}

func (s *Server) handleWS(w http.ResponseWriter, r *http.Request) {
	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		// Upgrade already wrote an error response.
		return
	}

	user := s.authenticateWS(r.URL.Query().Get("token"))
	if user == nil {
		realtime.CloseWithCode(conn, wsCloseUnauthorized, "unauthorized")
		return
	}

	client := realtime.NewClient(s.hub, conn, user.ID, func(c *realtime.Client, frame []byte) {
		s.handleWSFrame(c, user, frame)
	})
	client.SetOnClose(func(last bool) {
		if last {
			s.hub.BroadcastExcept(user.ID, encodeJSON(presenceChanged{
				Type: "presence.changed", UserID: user.ID, Online: false,
			}))
		}
	})

	first := s.hub.Add(client)
	client.Send(encodeJSON(presenceSnapshot{Type: "presence.snapshot", UserIDs: s.hub.OnlineUserIDs()}))
	if first {
		s.hub.BroadcastExcept(user.ID, encodeJSON(presenceChanged{
			Type: "presence.changed", UserID: user.ID, Online: true,
		}))
	}

	// Run blocks until the connection is closed. The request context is still
	// alive for the lifetime of the connection.
	client.Run()
}

// authenticateWS validates the token after the handshake has been accepted, as
// required by the protocol (invalid tokens are closed with code 4001).
func (s *Server) authenticateWS(token string) *model.User {
	token = strings.TrimSpace(token)
	if token == "" {
		return nil
	}
	claims, err := s.tokens.Parse(token)
	if err != nil {
		return nil
	}
	user, err := s.store.UserByID(context.Background(), claims.UserID)
	if err != nil {
		return nil
	}
	return user
}

func (s *Server) handleWSFrame(c *realtime.Client, user *model.User, frame []byte) {
	var event wsInbound
	if err := json.Unmarshal(frame, &event); err != nil {
		c.Send(wsErrorPayload("INVALID_REQUEST", "invalid payload", ""))
		return
	}
	switch event.Type {
	case "ping":
		c.Send(encodeJSON(pongEvent{Type: "pong"}))
	case "message.send":
		s.handleSendMessage(c, user, event)
	default:
		c.Send(wsErrorPayload("INVALID_REQUEST", "unknown event", safeClientID(event.ClientID)))
	}
}

func (s *Server) handleSendMessage(c *realtime.Client, user *model.User, event wsInbound) {
	// clientId is echoed verbatim, so it is validated without trimming.
	clientID := event.ClientID
	if clientID == "" || utf8.RuneCountInString(clientID) > maxClientIDLength {
		c.Send(wsErrorPayload("INVALID_REQUEST", "clientId must be a non-empty string of at most 64 characters", ""))
		return
	}
	if event.ConversationID <= 0 {
		c.Send(wsErrorPayload("INVALID_REQUEST", "conversationId is required", clientID))
		return
	}
	content := strings.TrimSpace(event.Content)
	if content == "" {
		c.Send(wsErrorPayload("INVALID_REQUEST", "content is required", clientID))
		return
	}
	if utf8.RuneCountInString(content) > maxContentLength {
		c.Send(wsErrorPayload("INVALID_REQUEST", "content must be at most 2000 characters", clientID))
		return
	}

	ctx := context.Background()
	member, err := s.store.IsMember(ctx, event.ConversationID, user.ID)
	if err != nil {
		log.Printf("ws membership check: %v", err)
		c.Send(wsErrorPayload("INTERNAL", "internal server error", clientID))
		return
	}
	if !member {
		c.Send(wsErrorPayload("NOT_FOUND", "conversation not found", clientID))
		return
	}
	memberIDs, err := s.store.MemberIDs(ctx, event.ConversationID)
	if err != nil {
		log.Printf("ws member list: %v", err)
		c.Send(wsErrorPayload("INTERNAL", "internal server error", clientID))
		return
	}

	createdAt := model.Now()
	msg, duplicated, err := s.store.CreateMessageIdempotent(ctx, event.ConversationID, user.ID, content, clientID, createdAt)
	if err != nil {
		log.Printf("ws insert message: %v", err)
		c.Send(wsErrorPayload("INTERNAL", "internal server error", clientID))
		return
	}
	if duplicated && msg.ConversationID != event.ConversationID {
		c.Send(wsErrorPayload("INVALID_REQUEST", "clientId already used in another conversation", clientID))
		return
	}

	payload := encodeJSON(messageNew{Type: "message.new", ClientID: clientID, Message: *msg})
	if duplicated {
		// Retry of an already stored send: confirm to the sender's own
		// connections only and do not broadcast to other members again.
		s.hub.SendToUsers([]int64{user.ID}, payload)
		return
	}
	// Persisted before broadcast; includes the sender's other connections.
	s.hub.SendToUsers(memberIDs, payload)
}

func safeClientID(id string) string {
	if id == "" || utf8.RuneCountInString(id) > maxClientIDLength {
		return ""
	}
	return id
}

func encodeJSON(value any) []byte {
	payload, err := json.Marshal(value)
	if err != nil {
		log.Printf("marshal ws payload: %v", err)
		return []byte(`{"type":"error","code":"INTERNAL","message":"internal server error"}`)
	}
	return payload
}

func wsErrorPayload(code, message, clientID string) []byte {
	return encodeJSON(wsErrorEvent{Type: "error", Code: code, Message: message, ClientID: clientID})
}
