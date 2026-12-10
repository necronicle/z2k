package main

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/gotd/td/tg"
)

func TestTelegramDCMapRefreshAndReload(t *testing.T) {
	now := time.Now()
	path := filepath.Join(t.TempDir(), "tg.dc-map")
	cfg := &tg.Config{
		Expires: int(now.Add(time.Hour).Unix()),
		DCOptions: []tg.DCOption{
			{ID: 2, IPAddress: "149.154.167.41", Port: 443},
			{ID: 2, IPAddress: "149.154.167.92", Port: 443, MediaOnly: true},
			{ID: 2, IPAddress: "149.154.167.93", Port: 443, CDN: true},
			{ID: 2, IPAddress: "149.154.167.94", Port: 80, ThisPortOnly: true},
			{ID: 2, IPAddress: "149.154.167.95", Port: 443},
			{ID: 2, IPAddress: "149.154.167.95", Port: 443, MediaOnly: true},
			{ID: 2, IPAddress: "149.154.167.96", Port: 80, MediaOnly: true},
			{ID: 2, IPAddress: "149.154.167.96", Port: 443},
		},
	}
	result, err := updateTelegramDCMap(context.Background(), path, func(context.Context) (*tg.Config, error) {
		return cfg, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	reloaded := loadTelegramDCMap(path, now)
	for _, m := range []*telegramDCMap{result, reloaded} {
		if m == nil {
			t.Fatal("no map")
		}
		for _, ip := range []string{"149.154.167.41", "149.154.167.50", "149.154.167.96"} {
			if !m.matches(net.ParseIP(ip), 443, now) {
				t.Fatalf("%s missing from the general map", ip)
			}
		}
		for _, ip := range []string{"149.154.167.92", "149.154.167.93", "149.154.167.94", "149.154.167.95"} {
			if m.matches(net.ParseIP(ip), 443, now) {
				t.Fatalf("%s incorrectly included in the general map", ip)
			}
		}
	}
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	cfg.Expires = int(now.Add(-time.Second).Unix())
	for _, fetch := range []telegramConfigFetcher{
		func(context.Context) (*tg.Config, error) { return nil, errors.New("offline") },
		func(context.Context) (*tg.Config, error) { return cfg, nil },
	} {
		if _, err := updateTelegramDCMap(context.Background(), path, fetch); err == nil {
			t.Fatal("accepted a failed refresh")
		}
	}
	after, err := os.ReadFile(path)
	if err != nil || string(before) != string(after) {
		t.Fatal("failed refresh replaced the cached map")
	}
	if loadTelegramDCMap(path, now.Add(2*time.Hour)) != nil {
		t.Fatal("reloaded an expired map")
	}
}
