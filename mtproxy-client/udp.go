package main

// --telegram-udp: a second, independently authenticated WSS connection that
// carries Telegram voice UDP datagrams (endpoint-prefixed, one datagram per
// mux frame) through a TUN interface (z2ktg0). Off by default: without the flag
// no TUN is opened and the client behaves exactly as before.
//
// Readiness is published by the client itself — there is no supervisor daemon.
// Once the UDP WSS session is authenticated the client creates
// /tmp/z2k-log/tg-udp.ready and asks the routing helper to install the UDP
// policy; when the session dies the marker is removed BEFORE tearing down the
// policy, so neither watchdog nor NDM hook can resurrect a dead TUN route.

import (
	"context"
	"crypto/tls"
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"net/url"
	"os"
	"os/exec"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

var telegramUDP = flag.Bool("telegram-udp", false, "Telegram server UDP through a separate authenticated WSS/TUN (Linux)")

const udpReady = "/tmp/z2k-log/tg-udp.ready"

// Actions of the routing helper files/z2k-tg-redirect.sh: z2k_tg_udp_<action>.
// "ensure" is idempotent (it also runs from the NDM hook and the minute
// watchdog), "down" removes the policy.
const (
	udpRouteUp   = "ensure"
	udpRouteDown = "down"
)

type udpClientFlow struct {
	tuple udpTuple
	last  time.Time
}

type udpClientQueued struct {
	b  []byte
	at time.Time
}

type udpClientSession struct {
	mu        sync.Mutex
	flows     map[uint16]udpClientFlow
	ids       map[udpTuple]uint16
	next      uint16
	lastSweep time.Time
	queue     chan udpClientQueued
}

func newUDPClientSession() *udpClientSession {
	return &udpClientSession{
		flows:     make(map[uint16]udpClientFlow),
		ids:       make(map[udpTuple]uint16),
		lastSweep: time.Now(),
		queue:     make(chan udpClientQueued, 64),
	}
}

func (s *udpClientSession) packet(t udpTuple, b []byte) {
	now := time.Now()
	s.mu.Lock()
	if len(s.flows) >= 64 || now.Sub(s.lastSweep) >= time.Second {
		s.lastSweep = now
		for id, f := range s.flows {
			if now.Sub(f.last) > 90*time.Second {
				delete(s.flows, id)
				delete(s.ids, f.tuple)
			}
		}
	}
	id := s.ids[t]
	if id == 0 {
		if len(s.flows) >= 64 {
			s.mu.Unlock()
			return
		}
		for {
			s.next++
			if s.next != 0 {
				if _, ok := s.flows[s.next]; !ok {
					break
				}
			}
		}
		id = s.next
		s.ids[t] = id
	}
	s.flows[id] = udpClientFlow{t, now}
	s.mu.Unlock()

	frame := encodeUDPDatagramFrame(id, t.dst, b)
	select {
	case s.queue <- udpClientQueued{frame, now}:
	default:
	}
}

func (s *udpClientSession) reply(msg []byte) ([]byte, error) {
	return s.replyInto(msg, nil, nil)
}

func (s *udpClientSession) replyInto(msg, dstBuf []byte, onInfo func(kind byte, arg uint32, text string)) ([]byte, error) {
	f, e := decodeMuxFrame(msg)
	if e != nil {
		return nil, e
	}
	if f.StreamID == 0 && f.MsgType == muxINFO {
		if onInfo != nil {
			if kind, arg, text, err := decodeInfo(f.Payload); err == nil {
				onInfo(kind, arg, text)
			}
		}
		return nil, nil
	}
	if f.MsgType != udpData {
		return nil, fmt.Errorf("bad UDP reply")
	}
	dst, data, ok := readUDPEndpoint(f.Payload)
	if !ok {
		return nil, fmt.Errorf("bad UDP reply")
	}
	now := time.Now()
	s.mu.Lock()
	flow, exists := s.flows[f.StreamID]
	if !exists {
		s.mu.Unlock()
		return nil, nil
	}
	if dst != flow.tuple.dst {
		s.mu.Unlock()
		return nil, fmt.Errorf("UDP reply endpoint changed")
	}
	flow.last = now
	s.flows[f.StreamID] = flow
	src := flow.tuple.src
	s.mu.Unlock()

	return makeUDPPacketInto(dstBuf, udpTuple{dst, src}, data), nil
}

func (tc *tunnelClient) onUDPControl(kind byte, arg uint32, text string) {
	switch kind {
	case infoRetryAfter:
		if arg > maxRetryAfterSec {
			arg = maxRetryAfterSec
		}
		tc.udpRetryAfter.Store(int64(arg))
		log.Printf("[udp] релей просит переподключиться через %d с (%s)", arg, text)
	case infoClockSkew:
		log.Printf("[udp] релей: часы разошлись на %d с", int32(arg))
	case infoGoodbye:
		log.Printf("[udp] релей закрывает сессию: %s %s", reasonName(byte(arg)), text)
	}
}

func (tc *tunnelClient) dialUDP() (*websocket.Conn, error) {
	id := tc.identity.Load()
	if id == nil || !tc.useID.Load() {
		return nil, errNotRegistered
	}
	// Use the relay assignment the TCP path already holds, if any: the UDP
	// channel must land on the same relay as the data path.
	endpoint := tc.tunnelURL
	if r := tc.routeSnapshot(); r != nil {
		endpoint = r.URL
	}
	ws, err := tc.dialUDPAt(endpoint, id)
	var assigned *relayRouteError
	if errors.As(err, &assigned) {
		if endpoint != tc.tunnelURL {
			return nil, fmt.Errorf("assigned relay cannot redirect again")
		}
		r := &cachedRoute{Authority: tc.tunnelURL, URL: assigned.URL, MaxConnections: assigned.MaxConnections}
		if !validAssignedRoute(*r) {
			return nil, fmt.Errorf("invalid relay assignment")
		}
		return tc.dialUDPAt(r.URL, id)
	}
	return ws, err
}

func (tc *tunnelClient) dialUDPAt(endpoint string, id *relayIdentity) (*websocket.Conn, error) {
	u, e := url.Parse(endpoint)
	if e != nil {
		return nil, e
	}
	q := u.Query()
	q.Set("transport", "udp-v1")
	u.RawQuery = q.Encode()
	d := websocket.Dialer{
		TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12, InsecureSkipVerify: false},
		HandshakeTimeout:  10 * time.Second,
		EnableCompression: false,
		Subprotocols:      []string{"z2k-udp-v1"},
		NetDial: func(network, addr string) (net.Conn, error) {
			conn, err := net.DialTimeout("tcp4", relayDialAddr(addr), 10*time.Second)
			if err != nil {
				return nil, err
			}
			if tcpConn, ok := conn.(*net.TCPConn); ok {
				_ = tcpConn.SetNoDelay(true)
			}
			return conn, nil
		},
	}
	ws, resp, e := d.DialContext(tc.ctx, u.String(), nil)
	if resp != nil && resp.Body != nil {
		resp.Body.Close()
	}
	if e != nil {
		return nil, e
	}
	if ws.Subprotocol() != "z2k-udp-v1" {
		ws.Close()
		return nil, fmt.Errorf("relay does not support UDP-v1")
	}
	configureWSKeepalive(ws)
	// Separate handshake state; never change the TCP connection's window/version.
	h := &tunnelClient{}
	if e = h.handshakeV2(ws, id); e != nil {
		ws.Close()
		return nil, e
	}
	ws.SetReadLimit(3 + 19 + udpMaxPayload)
	return ws, nil
}

func udpShellPath() string {
	if _, err := os.Stat("/opt/bin/sh"); err == nil {
		return "/opt/bin/sh"
	}
	return "/bin/sh"
}

func udpRoute(ctx context.Context, action string) error {
	cctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	return exec.CommandContext(cctx, udpShellPath(), "-c", `. /opt/zapret2/z2k-tg-redirect.sh; "z2k_tg_udp_$1"`, "sh", action).Run()
}

func (tc *tunnelClient) runUDP() {
	tun, e := openUDPTun("z2ktg0")
	if e != nil {
		log.Printf("[udp] disabled: %v", e)
		return
	}
	defer tun.Close()
	tc.runUDPTransport(tun, udpReady, udpRoute, tc.dialUDP)
}

// runUDPTransport owns readiness and routing; privileged shell transitions stay at its boundary.
func (tc *tunnelClient) runUDPTransport(tun *os.File, readyPath string, route func(context.Context, string) error, dial func() (*websocket.Conn, error)) {
	withdraw := func() {
		// Revoke capability first: watchdog and NDM hook must never restore a dead route.
		_ = os.Remove(readyPath)
		if err := route(context.Background(), udpRouteDown); err != nil {
			log.Printf("[udp] route cleanup: %v", err)
		}
	}
	_ = os.Remove(readyPath)
	defer withdraw()

	var mu sync.Mutex
	var active *udpClientSession
	go func() {
		<-tc.ctx.Done()
		tun.Close()
	}()
	go func() {
		b := make([]byte, 2048)
		for {
			n, err := tun.Read(b)
			if err != nil {
				return
			}
			t, data, ok := parseUDPPacket(b[:n])
			if !ok {
				continue
			}
			mu.Lock()
			s := active
			mu.Unlock()
			if s != nil {
				s.packet(t, data)
			}
		}
	}()

	failures := 0
	for tc.ctx.Err() == nil {
		started := time.Now()
		ws, err := dial()
		if err == nil {
			s := newUDPClientSession()
			mu.Lock()
			active = s
			mu.Unlock()
			if err = os.WriteFile(readyPath, []byte("udp-v1\n"), 0600); err == nil {
				err = route(tc.ctx, udpRouteUp)
			}
			if err != nil {
				log.Printf("[udp] route setup: %v", err)
				ws.Close()
			} else {
				tc.mu.Lock()
				tc.udpWS = ws
				tc.mu.Unlock()
				log.Printf("[udp] connected; Telegram UDP via separate WSS")
				tc.serveUDP(ws, tun, s)
				tc.mu.Lock()
				if tc.udpWS == ws {
					tc.udpWS = nil
				}
				tc.mu.Unlock()
			}
			// The session is gone: retract readiness and policy BEFORE backing off,
			// so LAN packets never blackhole into an undriven TUN.
			mu.Lock()
			active = nil
			mu.Unlock()
			ws.Close()
			withdraw()
		} else if !errors.Is(err, errNotRegistered) {
			log.Printf("[udp] connect: %v", err)
		}

		if errors.Is(err, errNotRegistered) {
			select {
			case <-tc.ctx.Done():
				return
			case <-time.After(jitter(backoffFor(failures))):
			}
			continue
		}

		if ra := tc.udpRetryAfter.Swap(0); ra > 0 {
			failures = 0
			wait := jitter(time.Duration(ra) * time.Second)
			select {
			case <-tc.ctx.Done():
				return
			case <-time.After(wait):
			}
			continue
		}

		if time.Since(started) >= time.Minute {
			failures = 0
		} else {
			failures++
		}
		select {
		case <-tc.ctx.Done():
			return
		case <-time.After(jitter(backoffFor(failures))):
		}
	}
}

func (tc *tunnelClient) serveUDP(ws *websocket.Conn, tun *os.File, s *udpClientSession) {
	ctx, cancel := context.WithCancel(tc.ctx)
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer ws.Close()
		ping := time.NewTicker(wsPingInterval)
		defer ping.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ping.C:
				if ws.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)) != nil {
					return
				}
			case d := <-s.queue:
				if time.Since(d.at) > 200*time.Millisecond {
					continue
				}
				_ = ws.SetWriteDeadline(time.Now().Add(time.Second))
				if ws.WriteMessage(websocket.BinaryMessage, d.b) != nil {
					return
				}
			}
		}
	}()
	defer func() {
		cancel()
		ws.Close()
		<-done
	}()

	pktBuf := make([]byte, 40+8+udpMaxPayload)
	lastDeadline := time.Now()
	for {
		kind, b, e := ws.ReadMessage()
		if e != nil {
			return
		}
		if now := time.Now(); now.Sub(lastDeadline) >= 5*time.Second {
			_ = ws.SetReadDeadline(now.Add(wsReadTimeout))
			lastDeadline = now
		}
		if kind != websocket.BinaryMessage {
			return
		}
		p, e := s.replyInto(b, pktBuf, tc.onUDPControl)
		if e != nil {
			return
		}
		if p != nil {
			if _, e = tun.Write(p); e != nil {
				return
			}
		}
	}
}
