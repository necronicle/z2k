package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestTelegramDCMapRefreshAndReload(t *testing.T) {
	now := time.Now()
	path := filepath.Join(t.TempDir(), "tg.dc-map")
	fresh := fmt.Sprintf("%d\n149.154.167.41\nV 2001:67c:4e8::1 -\n", now.Add(time.Hour).Unix())
	decode := func(code int, body string) (*telegramDCMap, error) {
		return decodeMapResponse(&http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body))})
	}
	for _, bad := range []string{"1\n149.154.167.41\n", fresh + "broken", fresh + "M 149.154.167.42 -", fresh + "P 149.154.167.42 -", fresh + "R 149.154.167.42 443 -", fresh + strings.Repeat("x", maxBytes)} {
		calls := 0
		fetch := func(ctx context.Context) (*telegramDCMap, error) {
			return fetchFromMirrors(ctx, []string{"primary", "backup"}, func(_ context.Context, ip string) (*telegramDCMap, error) {
				calls++
				if ip == "primary" {
					return decode(200, bad)
				}
				return decode(200, fresh)
			})
		}
		if _, err := updateTelegramDCMap(t.Context(), path, fetch); err != nil || calls != 2 {
			t.Fatalf("fallback %d %v", calls, err)
		}
	}
	for range 2 {
		if loadTelegramDCMap(path, now) == nil {
			t.Fatal("reload")
		}
	}
	before, _ := os.ReadFile(path)
	calls := 0
	_, err := updateTelegramDCMap(t.Context(), path, func(ctx context.Context) (*telegramDCMap, error) {
		return fetchFromMirrors(ctx, []string{"primary", "backup"}, func(context.Context, string) (*telegramDCMap, error) { calls++; return decode(503, fresh) })
	})
	if err == nil || calls != 2 {
		t.Fatal("both failed")
	}
	after, err := os.ReadFile(path)
	if err != nil || string(before) != string(after) {
		t.Fatal("failed refresh replaced the cached map")
	}
	if loadTelegramDCMap(path, now.Add(2*time.Hour)) != nil {
		t.Fatal("reloaded an expired map")
	}
}

func TestTelegramDCMapSlowRefresh(t *testing.T) {
	dir := t.TempDir()
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		tc := &tunnelClient{ctx: ctx, identityPath: filepath.Join(dir, "id"), writer: &wsWriter{}}
		tc.v2.Store(true)
		wantMinutes := []int{1, 2, 4, 8, 15, 15, 1, 1}
		var finished time.Time
		attempt := 0
		tc.telegramDCMapLoop(func(context.Context) (*telegramDCMap, error) {
			if attempt > 0 {
				want := time.Duration(wantMinutes[attempt-1]) * time.Minute
				if got := time.Since(finished); got != want {
					t.Fatalf("after attempt %d: waited %v, want %v", attempt, got, want)
				}
			}
			attempt++
			defer func() { finished = time.Now() }()
			switch attempt {
			case 7:
				return &telegramDCMap{expires: time.Now().Add(time.Minute)}, nil
			case len(wantMinutes) + 1:
				cancel()
				return nil, context.Canceled
			}
			time.Sleep(90 * time.Second)
			return nil, errors.New("timeout")
		})
		if attempt != len(wantMinutes)+1 {
			t.Fatalf("loop exited after %d attempts", attempt)
		}
	})
}

func TestLiveMapMirrors(t *testing.T) {
	if os.Getenv("Z2K_MAP_LIVE") != "1" {
		t.Skip("online")
	}
	for _, ip := range []string{"109.120.146.246", "85.192.60.175"} {
		m, err := downloadMap(t.Context(), ip)
		if err != nil {
			t.Fatal(err)
		}
		t.Log(ip, len(m.addresses), len(m.routes), m.expires)
	}
}
