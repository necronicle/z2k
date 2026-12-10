package main

import (
	"bytes"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestTelegramDCMap(t *testing.T) {
	now := time.Unix(10000, 0)
	for _, raw := range []string{"10000\n149.154.167.51\n", "96401\n149.154.167.51\n", "10001\n::1\n", "10001\n149.154.167.51\ninvalid\n", "10001\n"} {
		if parseTelegramDCMap(strings.NewReader(raw), now) != nil {
			t.Fatalf("accepted invalid map %q", raw)
		}
	}
	m := parseTelegramDCMap(strings.NewReader("10001\n149.154.167.51\n"), now)
	ip := net.IPv4(149, 154, 167, 51)
	if m == nil || !m.matches(ip, 443, now) || m.matches(ip, 80, now) ||
		m.matches(ip, 443, now.Add(time.Second)) ||
		!m.matches(net.IPv4(149, 154, 167, 50), 443, now.Add(time.Second)) {
		t.Fatal("DC map classification or expiry is wrong")
	}
}

func TestTelegramGeneralTunnelRouting(t *testing.T) {
	mainRelay := newFakeRelay(t)
	chatRelay := newFakeRelay(t)
	upgrader := websocket.Upgrader{}
	var sessions atomic.Int32
	relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		if sessions.Add(1) == 1 {
			mainRelay.serve(ws)
		} else {
			chatRelay.serve(ws)
		}
	}))
	defer relay.Close()

	primary := newTestClient(t, mainRelay)
	defer primary.cancel()
	primary.tunnelURL = "ws" + strings.TrimPrefix(relay.URL, "http") + "/ws"
	id := primary.identity.Load()
	ws, err := primary.connectEndpoint(primary.tunnelURL, id)
	if err != nil {
		t.Fatal(err)
	}
	go primary.serveSession(ws)
	waitReady(t, mainRelay)

	primary.generalIdentity = id
	stop := primary.startGeneralTunnel()
	defer stop()
	secondary := primary.general.Load()
	if secondary == nil {
		t.Fatal("auxiliary session did not start")
	}
	chatRelay.client = secondary
	waitReady(t, chatRelay)
	if mainRelay.proto.Load() != 2 || chatRelay.proto.Load() != 2 {
		t.Fatal("both sessions must authenticate using v2")
	}
	if !bytes.Equal(<-mainRelay.authID, <-chatRelay.authID) {
		t.Fatal("auxiliary session used a different installation identity")
	}

	send := func(ip net.IP, relay *fakeRelay, payload string) net.Conn {
		t.Helper()
		srv, phone := phonePair(t)
		t.Cleanup(func() { phone.Close() })
		primary.openStream(srv, ip, 443)
		if _, err := phone.Write([]byte(payload)); err != nil {
			t.Fatal(err)
		}
		if frame := recvFrame(t, relay, muxDATA); string(frame.Payload) != payload {
			t.Fatalf("tunnel got %q, want %q", frame.Payload, payload)
		}
		return phone
	}
	chat := net.IPv4(149, 154, 167, 41)
	now := time.Now()
	primary.dcMap.Store(parseTelegramDCMap(strings.NewReader(fmt.Sprintf("%d\n%s\n", now.Add(time.Hour).Unix(), chat)), now))
	send(chat, chatRelay, "chat")
	media := send(net.IPv4(149, 154, 167, 51), mainRelay, "media")
	chatRelay.mu.Lock()
	_ = chatRelay.ws.Close()
	chatRelay.mu.Unlock()
	deadline := time.Now().Add(time.Second)
	for secondary.ready() && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if secondary.ready() {
		t.Fatal("auxiliary session did not close")
	}
	if _, err := media.Write([]byte("more media")); err != nil {
		t.Fatal(err)
	}
	if frame := recvFrame(t, mainRelay, muxDATA); string(frame.Payload) != "more media" {
		t.Fatalf("existing media stream got %q after auxiliary failure", frame.Payload)
	}
	send(chat, mainRelay, "chat fallback")
}

func TestWindowWriteFailurePreservesCredit(t *testing.T) {
	fr := newFakeRelay(t)
	tc := newTestClient(t, fr)
	ws, err := tc.connectEndpoint(tc.tunnelURL, tc.identity.Load())
	if err != nil {
		t.Fatal(err)
	}
	_ = ws.Close()
	st := newTunnelStream(1, nil, tc, &wsWriter{ws: ws})
	st.recvUnacked.Store(600)
	if err := st.sendWindow(600); err == nil {
		t.Fatal("WINDOW write succeeded on closed transport")
	}
	if got := st.recvUnacked.Load(); got != 600 {
		t.Fatalf("failed WINDOW lost credit: got %d, want 600", got)
	}
}
