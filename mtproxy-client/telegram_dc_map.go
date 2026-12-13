package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"time"

	"github.com/gotd/td/mtproto"
	"github.com/gotd/td/tg"
	"github.com/gotd/td/transport"
)

type telegramConfigFetcher func(context.Context) (*tg.Config, error)

type dcRole struct {
	id    int
	media bool
}

func telegramMapFromConfig(cfg *tg.Config, now time.Time) (*telegramDCMap, error) {
	expires := time.Unix(int64(cfg.Expires), 0)
	if !expires.After(now) || expires.After(now.Add(24*time.Hour)) {
		return nil, errors.New("invalid Telegram config expiry")
	}
	primary, alternate := make(map[netip.Addr]map[dcRole]struct{}), make(map[netip.Addr]map[dcRole]struct{})
	for _, option := range cfg.DCOptions {
		addr, err := netip.ParseAddr(option.IPAddress)
		if err != nil || !addr.Is4() || !validDCAddr(addr) || (option.Port != 443 && option.ThisPortOnly) {
			continue
		}
		group := primary
		if option.Port != 443 {
			group = alternate
		}
		if group[addr] == nil {
			group[addr] = make(map[dcRole]struct{})
		}
		group[addr][dcRole{option.ID, option.MediaOnly || option.CDN}] = struct{}{}
	}
	if len(primary)+len(alternate) == 0 {
		return nil, errors.New("Telegram config contains no eligible IPv4 endpoints")
	}
	for addr, roles := range alternate {
		if _, ok := primary[addr]; !ok {
			primary[addr] = roles
		}
	}
	fallback := netip.AddrFrom4([4]byte{149, 154, 167, 50})
	addresses := make(map[netip.Addr]struct{})
	if _, ok := primary[fallback]; !ok {
		addresses[fallback] = struct{}{}
	}
	for addr, roles := range primary {
		if len(roles) != 1 {
			continue
		}
		for role := range roles {
			if !role.media {
				addresses[addr] = struct{}{}
			}
		}
	}
	if len(addresses) == 0 || len(addresses) > 128 {
		return nil, fmt.Errorf("invalid general Telegram DC count: %d", len(addresses))
	}
	routes := buildDCRoutes(cfg.DCOptions)
	if len(routes) > 256 {
		return nil, errors.New("too many Telegram endpoints")
	}
	return &telegramDCMap{expires: expires, addresses: addresses, routes: routes}, nil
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
	cfg, err := fetch(ctx)
	if err != nil {
		return nil, err
	}
	m, err := telegramMapFromConfig(cfg, time.Now())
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
	for tc.ctx.Err() == nil {
		wait := time.Minute
		saved := tc.dcMap.Load()
		if tc.ready() && tc.v2.Load() && (force || saved == nil || len(saved.routes) == 0 || time.Until(saved.expires) <= 2*time.Minute) {
			force = false
			m, err := updateTelegramDCMap(tc.ctx, path, fetch)
			if err == nil {
				tc.dcMap.Store(m)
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

func (tc *tunnelClient) fetchTelegramConfig(ctx context.Context) (*tg.Config, error) {
	var lastErr error
	for _, bootstrap := range []struct {
		ip string
		dc int
	}{{"149.154.167.50", 2}, {"149.154.167.91", 4}} {
		cfg, err := requestTelegramConfig(ctx, bootstrap.dc, func(ctx context.Context) (net.Conn, error) {
			if ctx.Err() != nil || !tc.acquireConnection() {
				return nil, errors.New("Telegram config stream unavailable")
			}
			local, remote := net.Pipe()
			if !tc.tryOpenStream(remote, net.ParseIP(bootstrap.ip), 443, false) {
				local.Close()
				remote.Close()
				<-connSemaphore
				return nil, errors.New("primary tunnel unavailable")
			}
			return local, nil
		})
		if err == nil {
			return cfg, nil
		}
		lastErr = err
		if ctx.Err() != nil {
			break
		}
	}
	return nil, lastErr
}

func requestTelegramConfig(ctx context.Context, dc int, dial func(context.Context) (net.Conn, error)) (*tg.Config, error) {
	// На MIPS проверка параметров DH может занять больше минуты.
	const configTimeout = 2 * time.Minute
	requestCtx, cancel := context.WithTimeout(ctx, configTimeout)
	defer cancel()
	client := mtproto.New(func(dialCtx context.Context) (transport.Conn, error) {
		conn, err := dial(dialCtx)
		if err != nil {
			return nil, err
		}
		context.AfterFunc(requestCtx, func() { _ = conn.Close() })
		session, err := transport.Abridged.Handshake(conn)
		if err != nil {
			_ = conn.Close()
		}
		return session, err
	}, mtproto.Options{DC: dc, DialTimeout: configTimeout})
	var cfg *tg.Config
	err := client.Run(requestCtx, func(ctx context.Context) error {
		var response tg.Config
		query := &tg.InvokeWithLayerRequest{
			Layer: tg.Layer,
			Query: &tg.InitConnectionRequest{
				APIID: 4, DeviceModel: "Z2K", SystemVersion: "1", AppVersion: "1",
				SystemLangCode: "en", LangCode: "en", Query: &tg.HelpGetConfigRequest{},
			},
		}
		if err := client.Invoke(ctx, query, &response); err != nil {
			return err
		}
		cfg = &response
		cancel()
		return nil
	})
	if cfg != nil {
		return cfg, nil
	}
	if err == nil {
		err = errors.New("Telegram config request returned no response")
	}
	return nil, err
}
