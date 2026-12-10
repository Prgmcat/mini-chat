package main

import (
	"context"
	"errors"
	"log"
	"os"

	"mini-chat/server/internal/auth"
	"mini-chat/server/internal/config"
	"mini-chat/server/internal/model"
	"mini-chat/server/internal/store"
)

var demoUsers = []struct {
	Username string
	Nickname string
}{
	{Username: "alice", Nickname: "Alice"},
	{Username: "bob", Nickname: "Bob"},
	{Username: "carol", Nickname: "Carol"},
}

func main() {
	log.SetFlags(log.LstdFlags)
	cfg := config.Load()

	st, err := store.Open(cfg.DBPath)
	if err != nil {
		log.Fatalf("open database: %v", err)
	}
	defer func() { _ = st.Close() }()

	ctx := context.Background()
	for _, demo := range demoUsers {
		if _, err := st.UserByUsername(ctx, demo.Username); err == nil {
			log.Printf("%s already exists, skipping", demo.Username)
			continue
		} else if !errors.Is(err, store.ErrNotFound) {
			log.Fatalf("look up %s: %v", demo.Username, err)
		}

		hash, err := auth.HashPassword("123456")
		if err != nil {
			log.Fatalf("hash password for %s: %v", demo.Username, err)
		}
		if _, err := st.CreateUser(ctx, demo.Username, hash, demo.Nickname, auth.AvatarColor(demo.Username), model.Now()); err != nil {
			if errors.Is(err, store.ErrUsernameTaken) {
				log.Printf("%s was created concurrently, skipping", demo.Username)
				continue
			}
			log.Fatalf("create %s: %v", demo.Username, err)
		}
		log.Printf("created %s (%s)", demo.Username, demo.Nickname)
	}

	log.Printf("seed complete: %s", cfg.DBPath)
	_ = os.Stdout.Sync()
}
