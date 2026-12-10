package httpapi

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"golang.org/x/time/rate"

	"mini-chat/server/internal/auth"
	"mini-chat/server/internal/config"
	"mini-chat/server/internal/model"
	"mini-chat/server/internal/realtime"
	"mini-chat/server/internal/store"
)

const maxBodyBytes = 64 << 10

// Server wires HTTP handlers to the store, auth manager, and realtime hub.
type Server struct {
	cfg        config.Config
	store      *store.Store
	hub        *realtime.Hub
	tokens     *auth.Manager
	loginLimit *ipLimiter
	regLimit   *ipLimiter
	upgrader   websocket.Upgrader
	mux        *http.ServeMux
}

// NewServer constructs the API server.
func NewServer(cfg config.Config, st *store.Store, hub *realtime.Hub, tokens *auth.Manager) *Server {
	s := &Server{
		cfg:        cfg,
		store:      st,
		hub:        hub,
		tokens:     tokens,
		loginLimit: newIPLimiter(20, time.Minute),
		regLimit:   newIPLimiter(20, time.Minute),
		upgrader: websocket.Upgrader{
			ReadBufferSize:  4096,
			WriteBufferSize: 4096,
			// Development server: allow any origin (Flutter Web needs this).
			CheckOrigin: func(*http.Request) bool { return true },
		},
		mux: http.NewServeMux(),
	}
	s.routes()
	return s
}

// Handler returns the fully wrapped HTTP handler.
func (s *Server) Handler() http.Handler {
	return cors(s.mux)
}

func cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		w.Header().Set("Access-Control-Max-Age", "86400")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) routes() {
	s.mux.HandleFunc("GET /health", s.handleHealth)
	s.mux.HandleFunc("POST /api/auth/register", s.handleRegister)
	s.mux.HandleFunc("POST /api/auth/login", s.handleLogin)
	s.mux.HandleFunc("GET /api/me", s.authed(s.handleMe))
	s.mux.HandleFunc("GET /api/users", s.authed(s.handleUsers))
	s.mux.HandleFunc("GET /api/conversations", s.authed(s.handleListConversations))
	s.mux.HandleFunc("POST /api/conversations/dm", s.authed(s.handleCreateDM))
	s.mux.HandleFunc("POST /api/conversations/group", s.authed(s.handleCreateGroup))
	s.mux.HandleFunc("GET /api/conversations/{id}", s.authed(s.handleGetConversation))
	s.mux.HandleFunc("GET /api/conversations/{id}/messages", s.authed(s.handleListMessages))
	s.mux.HandleFunc("POST /api/conversations/{id}/read", s.authed(s.handleMarkRead))
	s.mux.HandleFunc("GET /ws", s.handleWS)
	s.mux.HandleFunc("/", s.handleNotFound)
}

// authed wraps a handler with bearer-token authentication.
func (s *Server) authed(next func(http.ResponseWriter, *http.Request, *model.User)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		header := strings.TrimSpace(r.Header.Get("Authorization"))
		const prefix = "Bearer "
		if len(header) <= len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
			writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authentication required")
			return
		}
		claims, err := s.tokens.Parse(strings.TrimSpace(header[len(prefix):]))
		if err != nil {
			writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid or expired token")
			return
		}
		user, err := s.store.UserByID(r.Context(), claims.UserID)
		if err != nil {
			if errors.Is(err, store.ErrNotFound) {
				writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "invalid or expired token")
				return
			}
			writeError(w, http.StatusInternalServerError, "INTERNAL", "internal server error")
			return
		}
		next(w, r, user)
	}
}

func (s *Server) handleNotFound(w http.ResponseWriter, r *http.Request) {
	writeError(w, http.StatusNotFound, "NOT_FOUND", "not found")
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// ------------------------------------------------------------------ helpers

type apiErrorBody struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type errorEnvelope struct {
	Error apiErrorBody `json:"error"`
}

func writeError(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, errorEnvelope{Error: apiErrorBody{Code: code, Message: message}})
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(value); err != nil {
		log.Printf("write response: %v", err)
	}
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	decoder := json.NewDecoder(r.Body)
	if err := decoder.Decode(dst); err != nil {
		return err
	}
	// The body must be exactly one JSON document. Trailing whitespace is fine;
	// anything else (a second document, stray characters) is invalid.
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		if err == nil {
			return fmt.Errorf("request body must contain a single JSON document")
		}
		return fmt.Errorf("unexpected content after JSON body: %w", err)
	}
	return nil
}

func (s *Server) fillOnline(users []model.UserPublic) {
	for i := range users {
		users[i].Online = s.hub.IsOnline(users[i].ID)
	}
}

func (s *Server) fillConversationOnline(conv *model.Conversation) {
	s.fillOnline(conv.Members)
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// ipLimiter is a per-IP token bucket.
type ipLimiter struct {
	mu       sync.Mutex
	limit    rate.Limit
	burst    int
	limiters map[string]*rate.Limiter
	lastSeen map[string]time.Time
}

func newIPLimiter(perMinute int, window time.Duration) *ipLimiter {
	return &ipLimiter{
		limit:    rate.Limit(float64(perMinute) / window.Seconds()),
		burst:    perMinute,
		limiters: make(map[string]*rate.Limiter),
		lastSeen: make(map[string]time.Time),
	}
}

func (l *ipLimiter) allow(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	lim, ok := l.limiters[ip]
	if !ok {
		lim = rate.NewLimiter(l.limit, l.burst)
		l.limiters[ip] = lim
	}
	l.lastSeen[ip] = now
	// Opportunistic cleanup so the maps cannot grow without bound.
	if len(l.limiters) > 1024 {
		for key, seen := range l.lastSeen {
			if now.Sub(seen) > 10*time.Minute {
				delete(l.lastSeen, key)
				delete(l.limiters, key)
			}
		}
	}
	return lim.Allow()
}
