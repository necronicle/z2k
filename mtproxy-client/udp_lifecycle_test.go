package main

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// A dead WSS must stop owning router routes even though the daemon stays alive,
// and partial setup failure must withdraw readiness BEFORE tearing down rules.
func TestUDPDisconnectWithdrawsRoutes(t *testing.T) {
	for _, setupFails := range []bool{false, true} {
		t.Run(map[bool]string{false: "disconnect", true: "partial_setup"}[setupFails], func(t *testing.T) {
			peer := make(chan *websocket.Conn, 1)
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				ws, e := (&websocket.Upgrader{}).Upgrade(w, r, nil)
				if e == nil {
					peer <- ws
				}
			}))
			defer srv.Close()
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			tc := &tunnelClient{ctx: ctx}
			tun, writer, e := os.Pipe()
			if e != nil {
				t.Fatal(e)
			}
			defer tun.Close()
			defer writer.Close()
			ready := filepath.Join(t.TempDir(), "ready")
			cleaned := make(chan struct{}, 1)
			installed := false
			route := func(_ context.Context, action string) error {
				switch action {
				case udpRouteUp:
					if _, e := os.Stat(ready); e != nil {
						t.Error("routes activated without readiness")
					}
					installed = true
					ws := <-peer
					ws.Close()
					if setupFails {
						return errors.New("partial route setup")
					}
				case udpRouteDown:
					if _, e := os.Stat(ready); !os.IsNotExist(e) {
						t.Error("watchdog can restore routes during cleanup")
					}
					if installed {
						installed = false
						cleaned <- struct{}{}
						cancel()
					}
				}
				return nil
			}
			dial := func() (*websocket.Conn, error) {
				ws, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
				return ws, e
			}
			done := make(chan struct{})
			go func() { defer close(done); tc.runUDPTransport(tun, ready, route, dial) }()
			select {
			case <-cleaned:
			case <-time.After(2 * time.Second):
				cancel()
				t.Error("disconnected UDP still owns routes")
			}
			cancel()
			select {
			case <-done:
			case <-time.After(2 * time.Second):
				t.Fatal("UDP worker did not stop")
			}
		})
	}
}

// End-to-end packet flow through serveUDP + udpClientSession over os.Pipe
// and a local WS echo relay: verifies bidirectional packet reconstruction.
func TestUDPTransportEndToEndPipe(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upg := websocket.Upgrader{Subprotocols: []string{"z2k-udp-v1"}}
		ws, err := upg.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		for {
			mt, msg, err := ws.ReadMessage()
			if err != nil {
				return
			}
			if err := ws.WriteMessage(mt, msg); err != nil {
				return
			}
		}
	}))
	defer srv.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tc := &tunnelClient{ctx: ctx}
	d := *websocket.DefaultDialer
	d.Subprotocols = []string{"z2k-udp-v1"}
	ws, _, err := d.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()

	tunReadFromWorker, workerTunWrite, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer tunReadFromWorker.Close()
	defer workerTunWrite.Close()

	s := newUDPClientSession()
	done := make(chan struct{})
	go func() {
		defer close(done)
		tc.serveUDP(ws, workerTunWrite, s)
	}()

	src := netip.MustParseAddrPort("192.168.1.50:49000")
	dst := netip.MustParseAddrPort("91.108.9.58:596")
	payload := []byte("voice-frame-596")
	s.packet(udpTuple{src, dst}, payload)

	buf := make([]byte, 2048)
	_ = tunReadFromWorker.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err := tunReadFromWorker.Read(buf)
	if err != nil {
		t.Fatalf("tun read: %v", err)
	}
	gotTuple, gotData, ok := parseUDPPacket(buf[:n])
	if !ok || gotTuple.src != dst || gotTuple.dst != src || !bytes.Equal(gotData, payload) {
		t.Fatalf("unexpected reply packet ok=%v tuple=%v data=%q", ok, gotTuple, gotData)
	}
	cancel()
	ws.Close()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("serveUDP did not exit on cancel")
	}
}

func TestUDPDialRejectsMissingSubprotocol(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Deliberately upgrade WITHOUT "z2k-udp-v1" subprotocol.
		ws, err := (&websocket.Upgrader{}).Upgrade(w, r, nil)
		if err == nil {
			defer ws.Close()
			_, _, _ = ws.ReadMessage()
		}
	}))
	defer srv.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tc := &tunnelClient{ctx: ctx}
	ws, err := tc.dialUDPAt("ws"+strings.TrimPrefix(srv.URL, "http"), &relayIdentity{})
	if ws != nil {
		ws.Close()
		t.Fatal("expected dialUDPAt to reject missing z2k-udp-v1 subprotocol")
	}
	if err == nil || !strings.Contains(err.Error(), "UDP-v1") {
		t.Fatalf("unexpected error: %v", err)
	}
}
