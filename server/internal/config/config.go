package config

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Config holds runtime configuration loaded from environment variables.
type Config struct {
	Port      string
	JWTSecret string
	DBPath    string
	TokenTTL  time.Duration
}

// Load reads configuration from the environment, applying protocol defaults.
func Load() Config {
	cfg := Config{
		Port:      envOr("PORT", "8787"),
		JWTSecret: envOr("JWT_SECRET", "dev-secret-change-me"),
		DBPath:    strings.TrimSpace(os.Getenv("DB_PATH")),
		TokenTTL:  7 * 24 * time.Hour,
	}
	if raw := strings.TrimSpace(os.Getenv("TOKEN_TTL")); raw != "" {
		if d, err := ParseTTL(raw); err == nil {
			cfg.TokenTTL = d
		}
	}
	if cfg.DBPath == "" {
		cfg.DBPath = defaultDBPath()
	}
	return cfg
}

func envOr(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

// ParseTTL accepts Go duration strings ("12h", "30m") and day suffixes ("7d").
func ParseTTL(raw string) (time.Duration, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return 0, fmt.Errorf("empty duration")
	}
	if strings.HasSuffix(s, "d") {
		days, err := strconv.ParseFloat(strings.TrimSpace(strings.TrimSuffix(s, "d")), 64)
		if err != nil || days <= 0 {
			return 0, fmt.Errorf("invalid day duration %q", raw)
		}
		return time.Duration(days * float64(24*time.Hour)), nil
	}
	d, err := time.ParseDuration(s)
	if err != nil {
		return 0, err
	}
	if d <= 0 {
		return 0, fmt.Errorf("duration must be positive")
	}
	return d, nil
}

// defaultDBPath resolves "server/data/mini-chat.db" relative to the current
// working directory. It works both when the process is started from the
// repository root and from the server/ module directory.
func defaultDBPath() string {
	if isFile("go.mod") {
		return filepath.Join("data", "mini-chat.db")
	}
	if isFile(filepath.Join("server", "go.mod")) {
		return filepath.Join("server", "data", "mini-chat.db")
	}
	return filepath.Join("data", "mini-chat.db")
}

func isFile(path string) bool {
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}
