package main

// UDP-v1 runs on its own authenticated WSS connection. No stream credit or
// TCP fallback: each 0x20 frame is one opaque datagram, including its endpoint.
import (
	"encoding/binary"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

const (
	udpData       = 0x20
	udpMaxPayload = 1472
	udpMaxFlows   = 64
	udpIdle       = 90 * time.Second
)

// One udp-v1 channel per authenticated install: the client runs one UDP
// transport per installation alongside its shared TCP mux session.
var udpInstalls = struct {
	sync.Mutex
	sessions map[string]*session
}{sessions: make(map[string]*session)}

var (
	udpLiveSessions atomic.Int64
	udpLiveFlows    atomic.Int64
)

func acquireUDPInstall(s *session) bool {
	udpInstalls.Lock()
	defer udpInstalls.Unlock()
	if s.relayID == "" || udpInstalls.sessions[s.relayID] != nil || len(udpInstalls.sessions) >= 2048 {
		return false
	}
	udpInstalls.sessions[s.relayID] = s
	udpLiveSessions.Store(int64(len(udpInstalls.sessions)))
	return true
}

func releaseUDPInstall(s *session) {
	udpInstalls.Lock()
	defer udpInstalls.Unlock()
	if udpInstalls.sessions[s.relayID] == s {
		delete(udpInstalls.sessions, s.relayID)
		udpLiveSessions.Store(int64(len(udpInstalls.sessions)))
	}
}

// Intentionally excludes --extra-cidrs, mapped IPv6, network/broadcast v4,
// and every local or multicast address. Numeric IP only; no DNS rebinding.
func allowedUDP(a netip.Addr) bool {
	if !a.IsGlobalUnicast() || a.IsPrivate() || a.Is4In6() {
		return false
	}
	if a.Is4() {
		v := a.As4()
		n := binary.BigEndian.Uint32(v[:])
		for _, r := range telegramV4 {
			if n&r.mask == r.net && n != r.net && n != r.net|^r.mask {
				return true
			}
		}
		return false
	}
	for _, p := range udpV6 {
		if p.Contains(a) {
			return true
		}
	}
	return false
}

var udpV6 = []netip.Prefix{
	netip.MustParsePrefix("2001:67c:4e8::/48"), netip.MustParsePrefix("2001:b28:f23c::/47"),
	netip.MustParsePrefix("2001:b28:f23f::/48"), netip.MustParsePrefix("2a0a:f280::/32"),
}

func decodeUDP(p []byte) (netip.AddrPort, []byte, bool) {
	if len(p) < 1 {
		return netip.AddrPort{}, nil, false
	}
	n := 0
	switch p[0] {
	case addrIPv4:
		n = 4
	case addrIPv6:
		n = 16
	default:
		return netip.AddrPort{}, nil, false
	}
	if len(p) < n+3 || len(p) > n+3+udpMaxPayload || (n == 16 && len(p) > 19+1452) {
		return netip.AddrPort{}, nil, false
	}
	a, ok := netip.AddrFromSlice(p[1 : 1+n])
	port := binary.BigEndian.Uint16(p[1+n : 3+n])
	if !ok || port == 0 {
		return netip.AddrPort{}, nil, false
	}
	return netip.AddrPortFrom(a, port), p[n+3:], true
}

// encodeUDPFrame encodes a mux header + binary endpoint header + datagram payload
// in one allocation for hot-path voice delivery.
func encodeUDPFrame(id uint16, header, data []byte) []byte {
	frame := make([]byte, 3+len(header)+len(data))
	binary.BigEndian.PutUint16(frame[0:2], id)
	frame[2] = udpData
	copy(frame[3:], header)
	copy(frame[3+len(header):], data)
	return frame
}

type udpFlow struct {
	closed      atomic.Bool
	conn        net.Conn
	dst         netip.AddrPort
	header      []byte
	last        time.Time
	deadlineSet time.Time
}

// The reader owns the flow table. Connected UDP sockets accept replies only
// from the original endpoint; returning a claimed endpoint never opens a socket.
var udpDial = func(a netip.AddrPort) (net.Conn, error) {
	return net.DialUDP("udp", nil, net.UDPAddrFromAddrPort(a))
}

type udpRate struct {
	at             time.Time
	packets, bytes float64
}

func (r *udpRate) allow(now time.Time, n int) bool {
	if r.at.IsZero() {
		r.at = now
		r.packets = 200
		r.bytes = 256 * 1024
	}
	elapsed := now.Sub(r.at).Seconds()
	if elapsed > 0 {
		r.at = now
		r.packets = min(200, r.packets+elapsed*500)
		r.bytes = min(256*1024, r.bytes+elapsed*512*1024)
	}
	if r.packets < 1 || r.bytes < float64(n) {
		return false
	}
	r.packets--
	r.bytes -= float64(n)
	return true
}

func (s *session) readUDPLoop() {
	s.ws.SetReadLimit(3 + 19 + udpMaxPayload)
	flows := map[uint16]*udpFlow{}
	var readers sync.WaitGroup
	var replyMu sync.Mutex
	var replyRate udpRate
	defer func() {
		for _, f := range flows {
			f.conn.Close()
		}
		readers.Wait()
	}()
	// Socket read deadlines bound idle lifetime even without new client packets.
	var inbound udpRate
	lastSweep := time.Now()
	lastWSDeadline := lastSweep
	for {
		kind, msg, err := s.ws.ReadMessage()
		if err != nil {
			s.killWith(classifyReadErr(err, "udp_read_err"))
			return
		}
		now := time.Now()
		if now.Sub(lastWSDeadline) >= 5*time.Second {
			_ = s.ws.SetReadDeadline(now.Add(*authReadTimeout))
			lastWSDeadline = now
		}
		id, mt, p, err := decodeFrame(msg)
		dst, data, ok := decodeUDP(p)
		if err != nil || kind != websocket.BinaryMessage || id == 0 || mt != udpData || !ok || !allowedUDP(dst.Addr()) {
			s.killWith("udp_protocol")
			return
		}
		if len(flows) >= udpMaxFlows || now.Sub(lastSweep) >= time.Second {
			lastSweep = now
			for k, fl := range flows {
				if fl.closed.Load() || now.Sub(fl.last) > udpIdle {
					fl.conn.Close()
					delete(flows, k)
				}
			}
		}
		if !inbound.allow(now, len(data)) {
			metrics.inc("relay_udp_drop_total", `reason="rate"`)
			continue
		}
		f := flows[id]
		if f != nil && f.closed.Load() {
			delete(flows, id)
			f = nil
		}
		if f != nil && f.dst != dst {
			s.killWith("udp_retarget")
			return
		}
		if f == nil {
			if len(flows) >= udpMaxFlows {
				metrics.inc("relay_udp_drop_total", `reason="flows"`)
				continue
			}
			if udpLiveFlows.Add(1) > 4096 {
				udpLiveFlows.Add(-1)
				metrics.inc("relay_udp_drop_total", `reason="node_flows"`)
				continue
			}
			c, e := udpDial(dst)
			if e != nil {
				udpLiveFlows.Add(-1)
				metrics.inc("relay_udp_drop_total", `reason="dial"`)
				continue
			}
			hdrLen := len(p) - len(data)
			hdr := make([]byte, hdrLen)
			copy(hdr, p[:hdrLen])
			f = &udpFlow{conn: c, dst: dst, header: hdr, last: now, deadlineSet: now}
			flows[id] = f
			_ = c.SetReadDeadline(now.Add(udpIdle))
			readers.Add(1)
			go func(id uint16, f *udpFlow) {
				defer readers.Done()
				s.udpReplies(id, f, &replyMu, &replyRate)
			}(id, f)
		}
		f.last = now
		if now.Sub(f.deadlineSet) >= 5*time.Second {
			_ = f.conn.SetReadDeadline(now.Add(udpIdle))
			f.deadlineSet = now
		}
		_ = f.conn.SetWriteDeadline(now.Add(200 * time.Millisecond))
		if _, e := f.conn.Write(data); e != nil {
			f.conn.Close()
			delete(flows, id)
			continue
		}
		s.rxBytes.Add(int64(len(data)))
		metrics.inc("relay_udp_datagrams_total", `direction="up"`)
	}
}

func (s *session) udpReplies(id uint16, f *udpFlow, rateMu *sync.Mutex, rate *udpRate) {
	defer udpLiveFlows.Add(-1)
	defer f.closed.Store(true)
	defer f.conn.Close()
	b := make([]byte, udpMaxPayload+1)
	isV6 := f.dst.Addr().Is6()
	for {
		n, err := f.conn.Read(b)
		if err != nil {
			return
		}
		if n > udpMaxPayload || (isV6 && n > 1452) {
			metrics.inc("relay_udp_drop_total", `reason="oversize"`)
			continue
		}
		now := time.Now()
		rateMu.Lock()
		allowed := rate.allow(now, n)
		rateMu.Unlock()
		if !allowed {
			metrics.inc("relay_udp_drop_total", `reason="rate"`)
			continue
		}
		frame := encodeUDPFrame(id, f.header, b[:n])
		select {
		case s.writer.datagrams <- udpQueued{frame, now}:
			s.txBytes.Add(int64(n))
			metrics.inc("relay_udp_datagrams_total", `direction="down"`)
		case <-s.done:
			return
		default:
			metrics.inc("relay_udp_drop_total", `reason="queue"`)
		}
	}
}
