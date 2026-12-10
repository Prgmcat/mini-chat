package model

import "time"

// TimeFormat is the single wire format used for every timestamp.
const TimeFormat = "2006-01-02T15:04:05.000Z"

// Now returns the current UTC time in the wire format.
func Now() string { return FormatTime(time.Now()) }

// FormatTime renders t in UTC using the wire format.
func FormatTime(t time.Time) string { return t.UTC().Format(TimeFormat) }

// User is the stored user record. PasswordHash never leaves the server.
type User struct {
	ID           int64
	Username     string
	PasswordHash string
	Nickname     string
	AvatarColor  string
	CreatedAt    string
}

// UserPublic is the user shape returned by the API.
type UserPublic struct {
	ID          int64  `json:"id"`
	Username    string `json:"username"`
	Nickname    string `json:"nickname"`
	AvatarColor string `json:"avatarColor"`
	Online      bool   `json:"online"`
}

// Public converts a stored user into its API representation.
func (u *User) Public() UserPublic {
	return UserPublic{
		ID:          u.ID,
		Username:    u.Username,
		Nickname:    u.Nickname,
		AvatarColor: u.AvatarColor,
	}
}

// Message is the message shape returned by REST and WebSocket.
type Message struct {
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

// Conversation is the conversation shape returned by the API.
type Conversation struct {
	ID          int64        `json:"id"`
	Type        string       `json:"type"`
	Name        *string      `json:"name"`
	Members     []UserPublic `json:"members"`
	LastMessage *Message     `json:"lastMessage"`
	UnreadCount int          `json:"unreadCount"`
	UpdatedAt   string       `json:"updatedAt"`
	CreatedAt   string       `json:"createdAt"`
}
