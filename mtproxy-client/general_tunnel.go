package main

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"time"
)

type telegramDCMap struct {
	expires   time.Time
	addresses map[netip.Addr]struct{}
	routes    map[netip.Addr]*dcRoute
}

func parseTelegramDCMap(r io.Reader, now time.Time) *telegramDCMap {
	const maxBytes = 32768
	limited := &io.LimitedReader{R: r, N: maxBytes + 1}
	scan := bufio.NewScanner(limited)
	if !scan.Scan() {
		return nil
	}
	epoch, err := strconv.ParseInt(scan.Text(), 10, 64)
	expires := time.Unix(epoch, 0)
	if err != nil || !expires.After(now) || expires.After(now.Add(24*time.Hour)) {
		return nil
	}
	addresses := make(map[netip.Addr]struct{})
	routes := make(map[netip.Addr]*dcRoute)
	for scan.Scan() {
		if strings.HasPrefix(scan.Text(), "R ") {
			parts := strings.Fields(scan.Text())
			if len(parts) != 4 || len(routes) >= 256 {
				return nil
			}
			ip, err := netip.ParseAddr(parts[1])
			if err != nil || !validDCAddr(ip) || routes[ip] != nil {
				return nil
			}
			port, err := strconv.Atoi(parts[2])
			if err != nil || !(port == 443 || port == 0 || (port == 5222 && ip.Is6())) {
				return nil
			}
			route := &dcRoute{port: port}
			if parts[3] != "-" {
				b, e := netip.ParseAddr(parts[3])
				if e != nil || !validDCAddr(b) || b.BitLen() != ip.BitLen() || b == ip || port == 0 {
					return nil
				}
				route.backup = b
			}
			routes[ip] = route
			continue
		}
		ip, err := netip.ParseAddr(scan.Text())
		if err != nil || !ip.Is4() || len(addresses) >= 128 {
			return nil
		}
		addresses[ip] = struct{}{}
	}
	if scan.Err() != nil || limited.N == 0 || len(addresses) == 0 {
		return nil
	}
	return &telegramDCMap{expires: expires, addresses: addresses, routes: routes}
}

func (m *telegramDCMap) matches(ip net.IP, port int, now time.Time) bool {
	if port != 443 {
		return false
	}
	if m == nil || !m.expires.After(now) {
		return ip.Equal(net.IPv4(149, 154, 167, 50))
	}
	addr, ok := netip.AddrFromSlice(ip)
	if !ok {
		return false
	}
	_, ok = m.addresses[addr.Unmap()]
	return ok
}

func (tc *tunnelClient) startGeneralTunnel() func() {
	path, id := tc.generalPath, tc.generalIdentity
	if id == nil || path.mode == "quic" || !tc.v2.Load() {
		return func() {}
	}
	general := newTunnelClient(tc.tunnelURL, tc.tunnelSecret)
	general.ctx, general.cancel = context.WithCancel(tc.ctx)
	tc.general.Store(general)
	go general.runGeneral(path, id)
	return func() {
		tc.general.Store(nil)
		general.cancel()
	}
}

func (tc *tunnelClient) runGeneral(primary relayPath, id *relayIdentity) {
	path := primary
	for tc.ctx.Err() == nil {
		tc.forceV1.Store(false)
		ws, err := tc.connectEndpointVia(tc.tunnelURL, id, &path)
		switch {
		case err == nil && tc.v2.Load():
			if tc.serveSession(ws) {
				path = path.alternate()
			}
		case err != nil && retryRelayTransport(err):
			path = primary
		case err == nil:
			_ = ws.Close()
			return
		}
		wait := max(5*time.Second, time.Duration(tc.retryAfter.Swap(0))*time.Second)
		select {
		case <-tc.ctx.Done():
			return
		case <-time.After(jitter(wait)):
		}
	}
}

func (tc *tunnelClient) ready() bool {
	tc.mu.Lock()
	defer tc.mu.Unlock()
	return tc.writer != nil
}
