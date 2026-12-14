package main

import (
	"net"
	"net/netip"
	"sync/atomic"
	"time"
)

// Each published snapshot owns its preferences. A replacement map cannot
// inherit a preference for an address whose role has changed.
type dcRoute struct {
	port        int
	backup      netip.Addr
	preferUntil atomic.Int64
}

type dcDial struct {
	original   netip.Addr
	route      *dcRoute
	viaBackup  bool
	retryUntil time.Time
}

func validDCAddr(ip netip.Addr) bool {
	return ip.IsGlobalUnicast() && !ip.IsPrivate() && !ip.Is4In6() && ip.Zone() == ""
}

// Refresh unknown destinations asynchronously. Never block the accept loop
// on discovery or replace an unexpired map after a failed refresh.
func (tc *tunnelClient) routeFor(ip net.IP, port int, now time.Time) (int, dcDial) {
	addr, _ := netip.AddrFromSlice(ip)
	addr = addr.Unmap()
	var r *dcRoute
	if m := tc.dcMap.Load(); m != nil && now.Before(m.expires) {
		r = m.routes[addr]
		if r == nil && (port == 443 || port == 5222) && !m.matches(ip, port, now) && !ip.Equal(net.IPv4(149, 154, 167, 99)) {
			next := tc.nextDiscovery.Load()
			if now.Unix() >= next && tc.nextDiscovery.CompareAndSwap(next, now.Add(5*time.Minute).Unix()) {
				select {
				case tc.discover <- struct{}{}:
				default:
				}
			}
		}
	}
	if addr.Is6() && port == 5222 {
		if r == nil || r.port == 0 {
			return 0, dcDial{}
		}
		port = r.port
	}
	if port != 443 || r == nil || !r.backup.IsValid() {
		return port, dcDial{}
	}
	return port, dcDial{original: addr, route: r, viaBackup: r.preferUntil.Load() > now.Unix(), retryUntil: now.Add(10 * time.Second)}
}

func (d dcDial) target() net.IP {
	if d.viaBackup {
		return d.route.backup.AsSlice()
	}
	return d.original.AsSlice()
}

// A failed CONNECT has not started either local I/O loop. Transfer both
// semaphore reservations and the untouched socket to one fresh stream ID.
// Late frames addressed to the old stream cannot reach the new one.
func (s *tunnelStream) retryMedia(reason byte, now time.Time) bool {
	d := s.dial
	if d.route == nil || s.writing.Load() {
		return false
	}
	if d.viaBackup {
		d.route.preferUntil.Store(0)
	}
	if m := s.client.dcMap.Load(); m == nil || !now.Before(m.expires) || m.routes[d.original] != d.route {
		return false
	}
	if (reason != rTimeout && reason != rDialFailed) || !now.Before(d.retryUntil) {
		return false
	}
	tc := s.client
	var replacement *tunnelStream
	tc.mu.Lock()
	if tc.writer == s.writer && tc.ctx.Err() == nil {
		id, ok := tc.freeStreamID()
		if ok {
			s.closeOnce.Do(func() {
				d.viaBackup = !d.viaBackup
				d.retryUntil = time.Time{}
				replacement = newTunnelStream(id, s.conn, tc, s.writer)
				replacement.dial = d
				replacement.semHeld.Store(s.semHeld.Swap(false))
				close(s.done)
				s.outq.close()
				tc.streams.Delete(s.id)
				tc.streams.Store(id, replacement)
			})
		}
	}
	tc.mu.Unlock()
	if replacement == nil {
		return false
	}
	replacement.sendConnect(d.target(), 443)
	return true
}
