//go:build relaylive

package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/binary"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// Run on a control client with a dedicated reusable install identity.
func TestLiveRelayPaths(t *testing.T) {
	secret, file := os.Getenv("Z2K_TUNNEL_SECRET"), os.Getenv("Z2K_CANARY_ID_FILE")
	if secret == "" || file == "" {
		t.Skip("requires a control installation")
	}
	id, err := loadOrMintIdentity(file)
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range relayPaths {
		t.Run(path.address+"/"+path.mode, func(t *testing.T) {
			url := "wss://" + relayName + "/ws"
			if err := id.registerVia(deriveRegisterURL(url), secret, &path); err != nil {
				t.Fatal("register:", err)
			}
			tc := newTunnelClient(url, secret)
			ws, err := tc.connectEndpointVia(url, id, &path)
			if err != nil {
				t.Fatal("authorize:", err)
			}
			defer ws.Close()
			if !tc.v2.Load() {
				t.Fatal("missing signed v2 authentication")
			}
			checkTelegramReply(t, ws)
		})
	}
}

func checkTelegramReply(t *testing.T, ws *websocket.Conn) {
	t.Helper()
	ws.SetReadDeadline(time.Now().Add(8 * time.Second))
	write := func(typ byte, data []byte) {
		t.Helper()
		if err := ws.WriteMessage(websocket.BinaryMessage, encodeMuxFrame(1, typ, data)); err != nil {
			t.Fatal(err)
		}
	}
	read := func(typ byte) []byte {
		t.Helper()
		for {
			_, msg, err := ws.ReadMessage()
			if err != nil {
				t.Fatal(err)
			}
			f, err := decodeMuxFrame(msg)
			if err != nil {
				t.Fatal(err)
			}
			if f.StreamID != 1 || f.MsgType == muxWINDOW {
				continue
			}
			if f.MsgType != typ {
				t.Fatalf("waiting for %d, received %d", typ, f.MsgType)
			}
			return f.Payload
		}
	}
	write(muxCONNECT, encodeConnectPayload(net.ParseIP("149.154.167.51"), 443))
	read(muxCONNECT_OK)
	// Telegram's public req_pq_multi/resPQ exchange, before account login.
	body := make([]byte, 40)
	now := time.Now()
	binary.LittleEndian.PutUint64(body[8:], uint64(now.Unix())<<32|(uint64(now.Nanosecond())<<32)/1e9&^3)
	binary.LittleEndian.PutUint32(body[16:], 20)
	binary.LittleEndian.PutUint32(body[20:], 0xbe7e8ef1)
	if _, err := rand.Read(body[24:]); err != nil {
		t.Fatal(err)
	}
	write(muxDATA, append([]byte{0xef, 10}, body...))
	var reply []byte
	for len(reply) < 41 {
		reply = append(reply, read(muxDATA)...)
	}
	if reply[0] >= 0x7f || binary.LittleEndian.Uint32(reply[21:]) != 0x05162463 || !bytes.Equal(reply[25:41], body[24:]) {
		t.Fatal("unexpected Telegram resPQ or nonce")
	}
}

// No listener on UDP; on TCP the fixture consumes at most 1308 bytes of the
// first record without replying. Release the sockets when the test finishes.
func TestLiveAutomaticReserve(t *testing.T) {
	secret, file := os.Getenv("Z2K_TUNNEL_SECRET"), os.Getenv("Z2K_CANARY_ID_FILE")
	if secret == "" || file == "" {
		t.Skip("requires a control installation")
	}
	id, err := loadOrMintIdentity(file)
	if err != nil {
		t.Fatal(err)
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); buf := make([]byte, 1308); c.Read(buf); <-ctx.Done() }()
		}
	}()
	saved := relayPaths
	defer func() { relayPaths = saved; officialRelay = relayPreference{} }()
	relayPaths = append([]relayPath(nil), saved...)
	for i := range relayPaths {
		if relayPaths[i].address == primaryRelay {
			relayPaths[i].address = ln.Addr().String()
		}
	}
	officialRelay = relayPreference{}
	url := "wss://" + relayName + "/ws"
	if err = id.register(deriveRegisterURL(url), secret); err != nil {
		t.Fatal(err)
	}
	if officialRelay.path.address != reserveRelay {
		t.Fatalf("unexpected registered path %v", officialRelay.path)
	}
	tc := newTunnelClient(url, secret)
	ws, err := tc.connectEndpoint(url, id)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	checkTelegramReply(t, ws)
}

// TestLiveTelegramLocalDCMap fetches Telegram's public config through a
// locally launched vps-relay and verifies the on-disk cache.
func TestLiveTelegramLocalDCMap(t *testing.T) {
	endpoint, secret := os.Getenv("Z2K_TEST_LOCAL_RELAY_URL"), os.Getenv("Z2K_TEST_LOCAL_RELAY_SECRET")
	if endpoint == "" || secret == "" {
		t.Skip("requires a loopback vps-relay and an ephemeral test secret")
	}
	u, err := url.Parse(endpoint)
	if err != nil || u.Scheme != "ws" || u.Hostname() != "127.0.0.1" || u.Path != "/ws" {
		t.Fatal("expected a loopback test relay URL")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	tc := newTunnelClient(endpoint, secret)
	tc.ctx = ctx
	tc.identityPath = filepath.Join(t.TempDir(), "relay-id")
	identity, err := loadOrMintIdentity(tc.identityPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := identity.register(deriveRegisterURL(endpoint), secret); err != nil {
		t.Fatal(err)
	}
	if connSemaphore == nil {
		connSemaphore = make(chan struct{}, 4096)
	}
	ws, err := tc.connectEndpoint(endpoint, identity)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		tc.serveSession(ws)
	}()
	defer func() {
		cancel()
		<-done
	}()
	for !tc.ready() {
		select {
		case <-ctx.Done():
			t.Fatal("test relay did not open")
		case <-time.After(time.Millisecond):
		}
	}
	cache := tc.identityPath + ".dc-map"
	m, err := updateTelegramDCMap(ctx, cache, tc.fetchTelegramConfig)
	if err != nil {
		t.Fatal(err)
	}
	if local := loadTelegramDCMap(cache, time.Now()); local == nil || len(local.addresses) != len(m.addresses) {
		t.Fatal("could not reload the fetched map")
	}
	t.Logf("Telegram returned %d general IPv4 addresses, expiry %s", len(m.addresses), m.expires.UTC())
}

// Force only the local read deadline after real AUTH_OK. The next dial must
// cross to the reserve and deliver a fresh Telegram nonce.
func TestLiveReadTimeoutReserve(t *testing.T) {
	secret, file := os.Getenv("Z2K_TUNNEL_SECRET"), os.Getenv("Z2K_CANARY_ID_FILE")
	if secret == "" || file == "" {
		t.Skip("requires a control installation")
	}
	id, err := loadOrMintIdentity(file)
	if err != nil {
		t.Fatal(err)
	}
	officialRelay = relayPreference{}
	defer func() { officialRelay = relayPreference{} }()
	tc := newTunnelClient("wss://"+relayName+"/ws", secret)
	tc.ctx, tc.cancel = context.WithCancel(context.Background())
	defer tc.cancel()
	tc.identity.Store(id)
	tc.useID.Store(true)
	ws, err := tc.connectTunnelWS()
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	if tc.generalPath.address != primaryRelay {
		t.Fatalf("initial path %v", tc.generalPath)
	}
	if err := ws.SetReadDeadline(time.Now().Add(100 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	tc.serveSession(ws)
	next, err := tc.connectTunnelWS()
	if err != nil {
		t.Fatal(err)
	}
	defer next.Close()
	if tc.generalPath.address != reserveRelay {
		t.Fatalf("reconnect path %v", tc.generalPath)
	}
	checkTelegramReply(t, next)
}
