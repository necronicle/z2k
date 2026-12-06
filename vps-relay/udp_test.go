package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/binary"
	"encoding/hex"
	"net"
	"net/netip"
	"os"
	"regexp"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func connectPayloadIPv6(ip string, port int) []byte {
	v6 := net.ParseIP(ip).To16()
	p := make([]byte, 19)
	p[0] = addrIPv6
	copy(p[1:17], v6)
	binary.BigEndian.PutUint16(p[17:19], uint16(port))
	return p
}

func TestUDPAllowlist(t *testing.T) {
	// --extra-cidrs must never leak into the UDP allowlist.
	oldExtra := append([]netRange(nil), extraV4...)
	t.Cleanup(func() { extraV4 = oldExtra })
	if err := parseExtraCIDRs("168.119.95.0/24"); err != nil {
		t.Fatal(err)
	}

	for _, a := range []string{"149.154.167.50", "91.108.4.1", "91.108.9.58", "2001:b28:f23c::1", "2001:b28:f23d::1", "2001:b28:f23f::1", "2001:67c:4e8::1", "2a0a:f280:203::1"} {
		if !allowedUDP(netip.MustParseAddr(a)) {
			t.Fatal(a)
		}
	}
	for _, a := range []string{"127.0.0.1", "192.168.1.1", "8.8.8.8", "224.0.0.1", "149.154.160.0", "149.154.175.255", "::ffff:149.154.167.50", "::1", "fe80::1", "168.119.95.238"} {
		if allowedUDP(netip.MustParseAddr(a)) {
			t.Fatal(a)
		}
	}
}

func udpTestConnection(t *testing.T, url string) (*websocket.Conn, string) {
	t.Helper()
	id, key := testInstall(t)
	d := *websocket.DefaultDialer
	d.Subprotocols = []string{"z2k-udp-v1"}
	ws, _, err := d.Dial(url+"?transport=udp-v1", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ws.Close() })
	if ws.Subprotocol() != "z2k-udp-v1" {
		t.Fatal("capability")
	}
	handshakeV2Over(t, ws, id, key, "udp-test")
	return ws, id
}

func TestUDPRelayDatagramIsolationAndForbidden(t *testing.T) {
	ln, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		b := make([]byte, 2048)
		for {
			n, a, e := ln.ReadFrom(b)
			if e != nil {
				return
			}
			_, _ = ln.WriteTo(b[:n], a)
		}
	}()
	var dials atomic.Int32
	old := udpDial
	udpDial = func(a netip.AddrPort) (net.Conn, error) {
		dials.Add(1)
		return net.Dial("udp4", ln.LocalAddr().String())
	}
	defer func() { udpDial = old }()
	ws, _ := udpTestConnection(t, startRelay(t))
	for i := 1; i <= 3; i++ {
		for _, n := range []int{0, 1, 1200, 1472} {
			p := append(connectPayload(tgTarget, 599), bytes.Repeat([]byte{byte(i)}, n)...)
			sendFrame(t, ws, uint16(i), udpData, p)
			got := expectFrame(t, ws, uint16(i), udpData, time.Second)
			if !bytes.Equal(got, p) {
				t.Fatalf("boundary %d/%d", i, n)
			}
		}
	}
	if dials.Load() != 3 {
		t.Fatal("flow mapping", dials.Load())
	}
	// IPv6 endpoint encapsulation
	p6 := append(connectPayloadIPv6("2001:b28:f23d::1", 1400), bytes.Repeat([]byte{0x66}, 1452)...)
	sendFrame(t, ws, 10, udpData, p6)
	got6 := expectFrame(t, ws, 10, udpData, time.Second)
	if !bytes.Equal(got6, p6) {
		t.Fatal("ipv6 roundtrip mismatch")
	}
	// Forbidden target closes session immediately without dialing.
	sendFrame(t, ws, 4, udpData, connectPayload("127.0.0.1", 9))
	_ = ws.SetReadDeadline(time.Now().Add(time.Second))
	if _, _, e := ws.ReadMessage(); e == nil {
		t.Fatal("forbidden accepted")
	}
	if dials.Load() != 4 {
		t.Fatal("forbidden dial")
	}
}

func TestUDPRetargetRejected(t *testing.T) {
	ln, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	old := udpDial
	udpDial = func(a netip.AddrPort) (net.Conn, error) {
		return net.Dial("udp4", ln.LocalAddr().String())
	}
	defer func() { udpDial = old }()

	ws, _ := udpTestConnection(t, startRelay(t))
	sendFrame(t, ws, 1, udpData, append(connectPayload("91.108.9.58", 596), []byte("hi")...))
	sendFrame(t, ws, 1, udpData, append(connectPayload("91.108.9.119", 1400), []byte("retarget")...))
	_ = ws.SetReadDeadline(time.Now().Add(time.Second))
	if _, _, e := ws.ReadMessage(); e == nil {
		t.Fatal("retarget on live association ID accepted")
	}
}

func TestUDPProtocolValidation(t *testing.T) {
	url := startRelay(t)
	id, key := testInstall(t)

	// Without z2k-udp-v1 subprotocol, relay must not negotiate it and must close session after v2 auth.
	ws := dialWS(t, url+"?transport=udp-v1")
	if ws.Subprotocol() == "z2k-udp-v1" {
		t.Fatal("unexpected subprotocol without client offer")
	}
	h := append([]byte{protoVersion2, 4}, "test"...)
	h = binary.BigEndian.AppendUint32(h, 0)
	sendFrame(t, ws, 0, muxHELLO, h)
	ack, err := decodeHelloAck(expectFrame(t, ws, 0, muxHELLO_ACK, time.Second))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := hex.DecodeString(id)
	msg := make([]byte, 40)
	copy(msg, raw)
	binary.BigEndian.PutUint64(msg[16:24], uint64(ack.ServerUnix))
	copy(msg[24:40], ack.Nonce[:])
	sendFrame(t, ws, 0, muxAUTHID, append(msg, ed25519.Sign(key, msg)...))
	ip := expectFrame(t, ws, 0, muxINFO, time.Second)
	kind, arg, _, _ := decodeInfo(ip)
	if kind != infoGoodbye || byte(arg) != rProtocol {
		t.Fatalf("expected GOODBYE(rProtocol), got kind=%d arg=%d", kind, arg)
	}

	// v1 client offering subprotocol must also be rejected for udp-v1.
	d := *websocket.DefaultDialer
	d.Subprotocols = []string{"z2k-udp-v1"}
	ws1, _, err := d.Dial(url+"?transport=udp-v1", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws1.Close()
	m1 := make([]byte, 24)
	copy(m1, raw)
	binary.BigEndian.PutUint64(m1[16:24], uint64(time.Now().Unix()))
	sendFrame(t, ws1, 0, muxAUTHID, append(m1, ed25519.Sign(key, m1)...))
	_ = ws1.SetReadDeadline(time.Now().Add(time.Second))
	if _, _, err := ws1.ReadMessage(); err == nil {
		t.Fatal("v1 client accepted for udp-v1")
	}
}

func TestUDPRateAndFrameBounds(t *testing.T) {
	var r udpRate
	now := time.Now()
	for i := 0; i < 200; i++ {
		if !r.allow(now, 1) {
			t.Fatal("burst")
		}
	}
	if r.allow(now, 1) {
		t.Fatal("unbounded packets")
	}
	if !r.allow(now.Add(time.Second), 100) {
		t.Fatal("no refill")
	}
	p := connectPayload(tgTarget, 599)
	if _, _, ok := decodeUDP(append(p, make([]byte, udpMaxPayload+1)...)); ok {
		t.Fatal("oversize v4")
	}
	p6 := connectPayloadIPv6("2001:b28:f23d::1", 599)
	if _, _, ok := decodeUDP(append(p6, make([]byte, 1453)...)); ok {
		t.Fatal("oversize v6")
	}
	for i := 0; i < len(p); i++ {
		if _, _, ok := decodeUDP(p[:i]); ok {
			t.Fatal("short endpoint")
		}
	}
}

func TestUDPInstallLimit(t *testing.T) {
	a := &session{relayID: "udp-quota-test"}
	b := &session{relayID: a.relayID}
	if !acquireUDPInstall(a) {
		t.Fatal("first channel rejected")
	}
	defer releaseUDPInstall(a)
	if acquireUDPInstall(b) {
		releaseUDPInstall(b)
		t.Fatal("second channel bypassed per-install quota")
	}
	releaseUDPInstall(b) // unrelated session must not release a's slot
	if acquireUDPInstall(b) {
		releaseUDPInstall(b)
		t.Fatal("non-owner released slot")
	}
	releaseUDPInstall(a)
	if !acquireUDPInstall(b) {
		t.Fatal("slot leaked after disconnect")
	}
	releaseUDPInstall(b)
}

func TestUDPInstallSecondConnectionAndRevocation(t *testing.T) {
	resetInstalls(t)
	url := startRelay(t)
	id, key := testInstall(t)
	d := *websocket.DefaultDialer
	d.Subprotocols = []string{"z2k-udp-v1"}
	ws1, _, err := d.Dial(url+"?transport=udp-v1", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ws1.Close() })
	handshakeV2Over(t, ws1, id, key, "udp-test")

	// Same install trying a second UDP connection must receive GOODBYE(rOverloaded).
	ws2, _, err := d.Dial(url+"?transport=udp-v1", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ws2.Close() })
	h := binary.BigEndian.AppendUint32([]byte{protoVersion2, 4, 't', 'e', 's', 't'}, 0)
	sendFrame(t, ws2, 0, muxHELLO, h)
	ack, err := decodeHelloAck(expectFrame(t, ws2, 0, muxHELLO_ACK, time.Second))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := hex.DecodeString(id)
	msg := append(raw, binary.BigEndian.AppendUint64(nil, uint64(ack.ServerUnix))...)
	msg = append(msg, ack.Nonce[:]...)
	sendFrame(t, ws2, 0, muxAUTHID, append(msg, ed25519.Sign(key, msg)...))
	ip := expectFrame(t, ws2, 0, muxINFO, time.Second)
	kind, arg, _, _ := decodeInfo(ip)
	if kind != infoGoodbye || byte(arg) != rOverloaded {
		t.Fatalf("second UDP session expected GOODBYE(rOverloaded), got kind=%d arg=%d", kind, arg)
	}

	// Kill live UDP session via installs.killInstall(id) and verify disconnect.
	if n := installs.killInstall(id); n != 1 {
		t.Fatalf("killed=%d want 1", n)
	}
	_ = ws1.SetReadDeadline(time.Now().Add(time.Second))
	if _, _, err := ws1.ReadMessage(); err == nil {
		t.Fatal("revoked UDP session stayed open")
	}
}

func TestUDPRelayAssignmentReturned(t *testing.T) {
	url := startRelay(t)
	id, key := testInstall(t)
	routeFixture(t, id)
	d := *websocket.DefaultDialer
	d.Subprotocols = []string{"z2k-udp-v1"}
	ws, _, err := d.Dial(url+"?transport=udp-v1", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	h := binary.BigEndian.AppendUint32([]byte{protoVersion2, 1, 'x'}, capRelayRoute)
	sendFrame(t, ws, 0, muxHELLO, h)
	ack, err := decodeHelloAck(expectFrame(t, ws, 0, muxHELLO_ACK, time.Second))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := hex.DecodeString(id)
	msg := append(raw, binary.BigEndian.AppendUint64(nil, uint64(ack.ServerUnix))...)
	msg = append(msg, ack.Nonce[:]...)
	sendFrame(t, ws, 0, muxAUTHID, append(msg, ed25519.Sign(key, msg)...))
	p := expectFrame(t, ws, 0, muxINFO, time.Second)
	kind, arg, text, err := decodeInfo(p)
	if err != nil || kind != infoRelayRoute || arg != 4096 || text != "wss://relay.example/ws" {
		t.Fatalf("unexpected assignment reply: kind=%d arg=%d text=%q err=%v", kind, arg, text, err)
	}
}

func TestUDPWriterDropsStaleMedia(t *testing.T) {
	s, client, cleanup := newTestSession(t)
	defer cleanup()
	s.writer.datagrams = make(chan udpQueued, 64)
	s.writer.datagrams <- udpQueued{[]byte("stale"), time.Now().Add(-time.Second)}
	s.writer.datagrams <- udpQueued{[]byte("fresh"), time.Now()}
	go s.writer.run()
	_ = client.SetReadDeadline(time.Now().Add(time.Second))
	_, b, e := client.ReadMessage()
	if e != nil || string(b) != "fresh" {
		t.Fatalf("queued old media: %q %v", b, e)
	}
}

func TestUDPAllowlistRouterAndFirewallParity(t *testing.T) {
	b, e := os.ReadFile("../files/z2k-tg-redirect.sh")
	if e != nil {
		t.Fatal(e)
	}
	re := regexp.MustCompile(`(?m)^Z2K_TG_CIDRS="([^"]+)"`)
	m := re.FindStringSubmatch(string(b))
	if len(m) != 2 {
		t.Fatal("router IPv4 ranges missing")
	}
	cidrs := strings.Fields(m[1])
	if len(cidrs) != len(telegramV4) {
		t.Fatal("router/server range count drift")
	}
	for _, s := range cidrs {
		p := netip.MustParsePrefix(s)
		ip := p.Addr().As4()
		r := netRange{net: binary.BigEndian.Uint32(ip[:]), mask: ^uint32(0) << (32 - p.Bits())}
		found := false
		for _, got := range telegramV4 {
			if got == r {
				found = true
			}
		}
		if !found {
			t.Fatalf("server missing %s", s)
		}
	}
	fw, e := os.ReadFile("../vps/config/z2k/telegram-udp-cidrs.txt")
	if e != nil {
		t.Fatal(e)
	}
	if strings.Join(strings.Fields(string(fw)), " ") != strings.Join(cidrs, " ") {
		t.Fatal("firewall/router allowlists drifted")
	}
	m = regexp.MustCompile(`(?m)^Z2K_TG_CIDRS6="([^"]+)"`).FindStringSubmatch(string(b))
	if len(m) != 2 {
		t.Fatal("router IPv6 ranges missing")
	}
	six := strings.Fields(m[1])
	if len(six) != len(udpV6) {
		t.Fatal("IPv6 count drift")
	}
	for _, s := range six {
		p := netip.MustParsePrefix(s)
		found := false
		for _, got := range udpV6 {
			if p == got || (got.Bits() < p.Bits() && got.Contains(p.Addr())) {
				found = true
			}
		}
		if !found {
			t.Fatalf("missing IPv6 range %s", s)
		}
	}
}

func BenchmarkEncodeUDPFrame(b *testing.B) {
	hdr := connectPayload(tgTarget, 596)
	data := bytes.Repeat([]byte{0x42}, 160)
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		f := encodeUDPFrame(1, hdr, data)
		if len(f) != 3+len(hdr)+len(data) {
			b.Fatal(len(f))
		}
	}
}
