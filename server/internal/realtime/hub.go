package realtime

import (
	"sort"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	writeWait  = 10 * time.Second
	pongWait   = 75 * time.Second
	sendBuffer = 64
	readLimit  = 64 << 10 // 64 KB, matching the HTTP request body limit
)

// Hub tracks live WebSocket connections per user.
type Hub struct {
	mu      sync.RWMutex
	clients map[int64]map[*Client]struct{}
}

// NewHub constructs an empty hub.
func NewHub() *Hub {
	return &Hub{clients: make(map[int64]map[*Client]struct{})}
}

// Add registers a client. It reports true when this is the user's first
// connection (the user just came online).
func (h *Hub) Add(c *Client) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	set, ok := h.clients[c.userID]
	if !ok {
		set = make(map[*Client]struct{})
		h.clients[c.userID] = set
	}
	first := len(set) == 0
	set[c] = struct{}{}
	return first
}

// Remove unregisters a client. It reports true when the user has no remaining
// connections (the user just went offline).
func (h *Hub) Remove(c *Client) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	set, ok := h.clients[c.userID]
	if !ok {
		return false
	}
	if _, present := set[c]; !present {
		return false
	}
	delete(set, c)
	if len(set) == 0 {
		delete(h.clients, c.userID)
		return true
	}
	return false
}

// IsOnline reports whether the user has at least one live connection.
func (h *Hub) IsOnline(userID int64) bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.clients[userID]) > 0
}

// Connections reports how many live connections the user currently has.
func (h *Hub) Connections(userID int64) int {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.clients[userID])
}

// OnlineUserIDs returns the ids of every online user, ascending.
func (h *Hub) OnlineUserIDs() []int64 {
	h.mu.RLock()
	ids := make([]int64, 0, len(h.clients))
	for id, set := range h.clients {
		if len(set) > 0 {
			ids = append(ids, id)
		}
	}
	h.mu.RUnlock()
	sort.Slice(ids, func(i, j int) bool { return ids[i] < ids[j] })
	return ids
}

// SendToUsers delivers payload to every connection of the given users.
func (h *Hub) SendToUsers(userIDs []int64, payload []byte) {
	h.mu.RLock()
	targets := make([]*Client, 0, len(userIDs))
	for _, userID := range userIDs {
		for c := range h.clients[userID] {
			targets = append(targets, c)
		}
	}
	h.mu.RUnlock()
	for _, c := range targets {
		c.Send(payload)
	}
}

// BroadcastExcept delivers payload to every connection not owned by excludeID.
func (h *Hub) BroadcastExcept(excludeID int64, payload []byte) {
	h.mu.RLock()
	targets := make([]*Client, 0, len(h.clients))
	for userID, set := range h.clients {
		if userID == excludeID {
			continue
		}
		for c := range set {
			targets = append(targets, c)
		}
	}
	h.mu.RUnlock()
	for _, c := range targets {
		c.Send(payload)
	}
}

// CloseAll closes every live connection. Used during server shutdown.
func (h *Hub) CloseAll() {
	h.mu.RLock()
	clients := make([]*Client, 0)
	for _, set := range h.clients {
		for c := range set {
			clients = append(clients, c)
		}
	}
	h.mu.RUnlock()
	for _, c := range clients {
		c.Close()
	}
}

// Client is a single WebSocket connection.
type Client struct {
	hub     *Hub
	conn    *websocket.Conn
	userID  int64
	handler func(*Client, []byte)
	onClose func(last bool)

	send chan []byte
	done chan struct{}
	once sync.Once
}

// NewClient wraps an upgraded connection. handler is called for every inbound
// text frame.
func NewClient(hub *Hub, conn *websocket.Conn, userID int64, handler func(*Client, []byte)) *Client {
	return &Client{
		hub:     hub,
		conn:    conn,
		userID:  userID,
		handler: handler,
		send:    make(chan []byte, sendBuffer),
		done:    make(chan struct{}),
	}
}

// UserID returns the authenticated user behind this connection.
func (c *Client) UserID() int64 { return c.userID }

// SetOnClose installs a callback invoked once after the connection is removed
// from the hub. last reports whether this was the user's final connection.
func (c *Client) SetOnClose(fn func(last bool)) { c.onClose = fn }

// Send queues a payload without blocking. A client that cannot keep up is
// closed rather than stalling broadcasts.
func (c *Client) Send(payload []byte) {
	select {
	case <-c.done:
		return
	default:
	}
	select {
	case c.send <- payload:
	case <-c.done:
	default:
		c.Close()
	}
}

// Close shuts the connection down exactly once and unregisters it.
func (c *Client) Close() {
	c.once.Do(func() {
		close(c.done)
		_ = c.conn.Close()
		last := c.hub.Remove(c)
		if c.onClose != nil {
			c.onClose(last)
		}
	})
}

// Run starts the write pump and blocks reading frames until the connection
// ends. It calls Close on return.
func (c *Client) Run() {
	defer c.Close()
	go c.writePump()

	c.conn.SetReadLimit(readLimit)
	_ = c.conn.SetReadDeadline(time.Now().Add(pongWait))
	c.conn.SetPongHandler(func(string) error {
		return c.conn.SetReadDeadline(time.Now().Add(pongWait))
	})

	for {
		_, data, err := c.conn.ReadMessage()
		if err != nil {
			return
		}
		_ = c.conn.SetReadDeadline(time.Now().Add(pongWait))
		c.handler(c, data)
	}
}

func (c *Client) writePump() {
	for {
		select {
		case payload := <-c.send:
			_ = c.conn.SetWriteDeadline(time.Now().Add(writeWait))
			if err := c.conn.WriteMessage(websocket.TextMessage, payload); err != nil {
				c.Close()
				return
			}
		case <-c.done:
			return
		}
	}
}

// CloseWithCode sends a close frame with an application close code, then
// closes the underlying connection. Used before a client is registered (for
// example, on an unauthorized handshake).
func CloseWithCode(conn *websocket.Conn, code int, reason string) {
	_ = conn.WriteControl(websocket.CloseMessage,
		websocket.FormatCloseMessage(code, reason), time.Now().Add(writeWait))
	_ = conn.Close()
}
