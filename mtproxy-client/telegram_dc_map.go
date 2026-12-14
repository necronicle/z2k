package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"math/rand/v2"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"time"
)

type telegramConfigFetcher func(context.Context) (*telegramDCMap, error)

const mapHost = "109.120.146.246.nip.io:9443"

func fetchTelegramConfig(ctx context.Context) (*telegramDCMap, error) {
	return fetchFromMirrors(ctx, []string{"109.120.146.246", "85.192.60.175"}, downloadMap)
}

func fetchFromMirrors(ctx context.Context, ips []string, get func(context.Context, string) (*telegramDCMap, error)) (*telegramDCMap, error) {
	var last error
	for _, ip := range ips {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		m, err := get(ctx, ip)
		if err == nil {
			return m, nil
		}
		last = err
	}
	return nil, last
}

func downloadMap(ctx context.Context, ip string) (*telegramDCMap, error) {
	// Override only the TCP destination. TLS and Host use the original name.
	tr := &http.Transport{DisableKeepAlives: true, Protocols: new(http.Protocols),
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, net.JoinHostPort(ip, "9443"))
		}}
	tr.Protocols.SetHTTP1(true)
	c := &http.Client{Transport: tr, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+mapHost+"/telegram-map/v1", nil)
	if err != nil {
		return nil, err
	}
	resp, err := c.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	return decodeMapResponse(resp)
}

func decodeMapResponse(resp *http.Response) (*telegramDCMap, error) {
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("DC map HTTP %d", resp.StatusCode)
	}
	// Stage the bounded response in tmpfs, never overwrite the working cache.
	f, err := os.CreateTemp("/tmp", ".z2k-map-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	n, err := io.Copy(f, io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if n > maxBytes {
		return nil, errors.New("oversized DC map")
	}
	if _, err = f.Seek(0, 0); err != nil {
		return nil, err
	}
	m := readDCMap(f, time.Now(), true)
	if m == nil {
		return nil, errors.New("invalid DC map")
	}
	return m, nil
}

func loadTelegramDCMap(path string, now time.Time) *telegramDCMap {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	return parseTelegramDCMap(f, now)
}

func updateTelegramDCMap(ctx context.Context, path string, fetch telegramConfigFetcher) (*telegramDCMap, error) {
	m, err := fetch(ctx)
	if err != nil {
		return nil, err
	}
	if err := saveTelegramDCMap(path, m); err != nil {
		return nil, err
	}
	return m, nil
}

func saveTelegramDCMap(path string, m *telegramDCMap) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".tg-dc-map-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()

	addrs := make([]string, 0, len(m.addresses))
	for addr := range m.addresses {
		addrs = append(addrs, addr.String())
	}
	for addr, r := range m.routes {
		backup := "-"
		if r.backup.IsValid() {
			backup = r.backup.String()
		}
		addrs = append(addrs, fmt.Sprintf("R %s %d %s", addr, r.port, backup))
	}
	slices.Sort(addrs)
	if _, err := fmt.Fprintln(f, m.expires.Unix()); err != nil {
		return err
	}
	for _, addr := range addrs {
		if _, err := fmt.Fprintln(f, addr); err != nil {
			return err
		}
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

func (tc *tunnelClient) telegramDCMapLoop(fetch telegramConfigFetcher) {
	path := tc.identityPath + ".dc-map"
	if saved := loadTelegramDCMap(path, time.Now()); saved != nil {
		tc.dcMap.Store(saved)
	}
	retry := time.Minute
	force := false
	lead := 2*time.Minute + time.Duration(rand.IntN(300))*time.Second
	for tc.ctx.Err() == nil {
		wait := time.Minute
		saved := tc.dcMap.Load()
		if tc.ready() && tc.v2.Load() && (force || saved == nil || time.Until(saved.expires) <= lead) {
			force = false
			m, err := updateTelegramDCMap(tc.ctx, path, fetch)
			if err == nil {
				tc.dcMap.Store(m)
				if time.Until(m.expires) <= lead {
					lead = time.Minute
				} else {
					lead = 2*time.Minute + time.Duration(rand.IntN(300))*time.Second
				}
				retry = time.Minute
				log.Printf("[tunnel] Telegram DC map refreshed (%d addresses, expires %s)", len(m.addresses), m.expires.UTC().Format(time.RFC3339))
			} else {
				wait = retry
				retry = min(2*retry, 15*time.Minute)
				if *verbose && tc.ctx.Err() == nil {
					log.Printf("[tunnel] Telegram DC map refresh failed: %v", err)
				}
			}
		}
		select {
		case <-tc.ctx.Done():
			return
		case <-tc.discover:
			force = true
		case <-time.After(wait):
		}
	}
}
