package main

import (
	"bytes"
	"io"
	"net"
	"net/netip"
	"path/filepath"
	"testing"
	"time"

	"github.com/gotd/td/tg"
)

func fixtureRoutes(t *testing.T) *telegramDCMap {
	t.Helper()
	opts := []tg.DCOption{
		{ID: 2, IPAddress: "149.154.167.41", Port: 443},
		{ID: 2, IPAddress: "149.154.167.92", Port: 443, MediaOnly: true},
		{ID: 2, IPAddress: "2001:67c:4e8::1", Port: 443},
		{ID: 2, IPAddress: "2001:67c:4e8::2", Port: 443, MediaOnly: true},
		{ID: 2, IPAddress: "2001:67c:4e8::3", Port: 443},
		{ID: 2, IPAddress: "2001:67c:4e8::3", Port: 5222, ThisPortOnly: true},
		{ID: 2, IPAddress: "2001:67c:4e8::4", Port: 443, TCPObfuscatedOnly: true},
	}
	m, err := telegramMapFromConfig(&tg.Config{Expires: int(time.Now().Add(time.Hour).Unix()), DCOptions: opts}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "dc-map")
	if err := saveTelegramDCMap(path, m); err != nil {
		t.Fatal(err)
	}
	m = loadTelegramDCMap(path, time.Now())
	if m == nil {
		t.Fatal("map reload")
	}
	return m
}

func TestDCSelection(t *testing.T) {
	tc := newTunnelClient("", "")
	m := fixtureRoutes(t)
	tc.dcMap.Store(m)
	now := time.Now()
	for _, tt := range []struct {
		ip   string
		port int
		alt  string
	}{
		{"2001:67c:4e8::2", 443, "2001:67c:4e8::1"},
		{"2001:67c:4e8::3", 5222, ""},
		{"2001:67c:4e8::4", 0, ""},
		{"2001:67c:4e8::5", 0, ""},
		{"149.154.167.92", 5222, ""},
	} {
		port, d := tc.routeFor(net.ParseIP(tt.ip), 5222, now)
		if port != tt.port || (d.route != nil) != (tt.alt != "") || (d.route != nil && d.route.backup.String() != tt.alt) {
			t.Errorf("%s port %d route %+v", tt.ip, port, d.route)
		}
	}
	if n, _ := tc.routeFor(net.ParseIP("2001:67c:4e8::3"), 5222, m.expires); n != 0 {
		t.Fatal("expired")
	}
	if m.routes[legacyDC2].backup.String() != "149.154.167.92" {
		t.Fatal("retired DC2")
	}
	if len(tc.discover) != 1 {
		t.Fatal("missing async refresh")
	}
	<-tc.discover
	tc.routeFor(net.ParseIP("2001:67c:4e8::6"), 5222, now.Add(time.Minute))
	if len(tc.discover) != 0 {
		t.Fatal("discovery storm")
	}
}

func TestRestrictedMedia(t *testing.T) {
	for _, bad := range []tg.DCOption{
		{CDN: true}, {TCPObfuscatedOnly: true}, {ThisPortOnly: true}, {Secret: []byte{1}}, {ID: 3}, {ID: 2, MediaOnly: true},
	} {
		bad.IPAddress = "149.154.167.41"
		bad.Port = 443
		if bad.ID == 0 {
			bad.ID = 2
		}
		opts := []tg.DCOption{{ID: 2, IPAddress: bad.IPAddress, Port: 443}, {ID: 2, IPAddress: "149.154.167.92", Port: 443, MediaOnly: true}, bad}
		if buildDCRoutes(opts)[netip.MustParseAddr("149.154.167.92")].backup.IsValid() {
			t.Fatal("ambiguous or restricted backup")
		}
	}
}

func TestMediaConnectRetry(t *testing.T) {
	fr := newFakeRelay(t)
	fr.manualConnect = true
	tc := newTestClient(t, fr)
	tc.dcMap.Store(fixtureRoutes(t))
	go tc.run()
	waitReady(t, fr)
	for i := 0; i < 100 && !tc.v2.Load(); i++ {
		time.Sleep(10 * time.Millisecond)
	}
	if !tc.v2.Load() {
		t.Fatal("not v2")
	}
	media := net.ParseIP("149.154.167.92")
	backup := net.ParseIP("149.154.167.41")
	srv, phone := phonePair(t)
	defer phone.Close()
	phone.SetDeadline(time.Now().Add(4 * time.Second))
	tc.openStream(srv, media, 443)
	first := recvFrame(t, fr, muxCONNECT)
	if !bytes.Equal(first.Payload, encodeConnectPayload(media, 443)) {
		t.Fatal("wrong original")
	}
	fr.send(encodeMuxFrame(first.StreamID, muxCONNECT_FAIL, []byte{rDialFailed}))
	next := recvFrame(t, fr, muxCONNECT)
	if first.StreamID == next.StreamID || !bytes.Equal(next.Payload, encodeConnectPayload(backup, 443)) {
		t.Fatal("bad retry")
	}
	fr.send(encodeMuxFrame(first.StreamID, muxCLOSE, nil))
	fr.send(encodeMuxFrame(next.StreamID, muxCONNECT_OK, nil))
	fr.send(encodeMuxFrame(next.StreamID, muxDATA, []byte("media")))
	buf := make([]byte, 5)
	if _, err := io.ReadFull(phone, buf); err != nil || string(buf) != "media" {
		t.Fatalf("%s %v", buf, err)
	}
	if len(tc.connectSem) != 0 {
		t.Fatal("leaked slot")
	}
	r := tc.dcMap.Load().routes[netip.MustParseAddr("149.154.167.92")]
	for i := 0; i < 100 && r.preferUntil.Load() == 0; i++ {
		time.Sleep(time.Millisecond)
	}
	if _, d := tc.routeFor(media, 443, time.Now()); !d.viaBackup {
		t.Fatal("backup not preferred")
	}
	if _, d := tc.routeFor(media, 443, time.Now().Add(65*time.Second)); d.viaBackup {
		t.Fatal("preference did not expire")
	}
	s2, c2 := phonePair(t)
	defer c2.Close()
	tc.openStream(s2, media, 443)
	f := recvFrame(t, fr, muxCONNECT)
	if !bytes.Equal(f.Payload, encodeConnectPayload(backup, 443)) {
		t.Fatal("not preferred")
	}
	fr.send(encodeMuxFrame(f.StreamID, muxCONNECT_FAIL, []byte{rDialFailed}))
	f = recvFrame(t, fr, muxCONNECT)
	if !bytes.Equal(f.Payload, encodeConnectPayload(media, 443)) {
		t.Fatal("did not return to original")
	}
	fr.send(encodeMuxFrame(f.StreamID, muxCONNECT_FAIL, []byte{rDialFailed}))
	c2.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := c2.Read(buf); err != io.EOF {
		t.Fatalf("more than one retry: %v", err)
	}
}

func TestMediaRetryBoundaries(t *testing.T) {
	tc := newTunnelClient("", "")
	m := fixtureRoutes(t)
	tc.dcMap.Store(m)
	now := time.Now()
	_, d := tc.routeFor(net.ParseIP("149.154.167.92"), 443, now)
	s := &tunnelStream{client: tc, dial: d}
	if s.retryMedia(3, now) || s.retryMedia(rDialFailed, now.Add(11*time.Second)) {
		t.Fatal("retried limit or deadline")
	}
	s.writing.Store(true)
	if s.retryMedia(rDialFailed, now) {
		t.Fatal("retried connected stream")
	}
	s.writing.Store(false)
	tc.dcMap.Store(fixtureRoutes(t))
	if s.retryMedia(rDialFailed, now) {
		t.Fatal("used stale route")
	}
}
