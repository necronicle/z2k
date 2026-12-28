package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRouteConsecutiveRounds(t *testing.T) {
	var state routeHealth
	for i, test := range []struct {
		good           int
		direct, served bool
		action, path   string
	}{
		{0, false, false, "hold", "down"},
		{0, false, false, "hold", "down"},
		{0, true, false, "hold", "direct"},
		{0, false, false, "hold", "down"},
		{0, false, false, "hold", "down"},
		{0, false, true, "hold", "traffic"},
		{0, false, false, "hold", "down"},
		{0, false, false, "hold", "down"},
		{0, false, false, "fallback", "down"},
		{0, false, true, "hold", "traffic"},
		{0, false, true, "hold", "traffic"},
		{0, false, true, "hold", "traffic"},
		{2, false, false, "hold", "proxy"},
		{1, false, false, "hold", "proxy"},
		{0, false, false, "hold", "down"},
		{0, true, false, "hold", "direct"},
		{0, true, false, "hold", "direct"},
		{0, true, false, "bridge", "direct"},
		{2, false, false, "bridge", "proxy"},
	} {
		sample := state.observe(test.good, 5, test.direct, test.served)
		if sample.action != test.action || sample.path != test.path || sample.live != test.good || sample.total != 5 {
			t.Fatalf("round %d: got %+v, want %s/%s and %d/5", i, sample, test.action, test.path, test.good)
		}
	}
}

func TestRouteHandshakesAreNotProof(t *testing.T) {
	for _, n := range []int{0, *probeBytes + 1024} {
		t.Run(fmt.Sprint(n), func(t *testing.T) {
			withProbeAgainst(t, startFakeMasqueProxy(t, n))
			p := &pool{all: []string{"127.0.0.1"}}
			good, total := p.probeAll()
			if total != 1 || (good == 1) != (n > 0) || p.liveCount() != 1 {
				t.Fatalf("body %d: verified=%d/%d, candidates=%d", n, good, total, p.liveCount())
			}
		})
	}
}

func TestRouteTrafficCreditIsBounded(t *testing.T) {
	p := &pool{}
	a := activityReader{r: strings.NewReader(strings.Repeat("x", 3*8192)), touch: func() {}, served: &p.served}
	io.CopyN(io.Discard, &a, 500)
	if p.served.Load() {
		t.Fatal("short flight masked an outage")
	}
	io.CopyN(io.Discard, &a, 8192)
	if !p.served.Swap(false) {
		t.Fatal("no evidence of a working connection")
	}
	io.Copy(io.Discard, &a)
	if p.served.Load() {
		t.Fatal("one existing download indefinitely masked new failures")
	}
}

func TestRouteDirectProbe(t *testing.T) {
	old := directLookup
	t.Cleanup(func() { directLookup = old })
	directLookup = func(ctx context.Context, h string) ([]string, error) {
		if h != "rutracker.org" {
			t.Fatalf("unexpected lookup %s", h)
		}
		if _, ok := ctx.Deadline(); !ok {
			t.Fatal("missing DNS budget")
		}
		return []string{"10.171.171.171", "127.0.0.1", "::1", "203.0.113.5"}, nil
	}
	cfg := selfSignedTLSConfig(t)
	for _, tc := range []struct {
		code, n int
		ok      bool
	}{{200, 8192, true}, {200, 0, false}, {403, 10000, false}, {520, 10000, false}} {
		var requests int
		ok := probeDirect(func(ctx context.Context, network, addr string) (net.Conn, error) {
			if network != "tcp" || addr != "203.0.113.5:443" {
				t.Fatalf("unsafe destination %s %s", network, addr)
			}
			requests++
			a, b := net.Pipe()
			go func() {
				defer b.Close()
				c := tls.Server(b, cfg)
				rd := bufio.NewReader(c)
				first, _ := rd.ReadString('\n')
				if first != "GET /forum/index.php HTTP/1.1\r\n" {
					return
				}
				for {
					s, err := rd.ReadString('\n')
					if err != nil {
						return
					}
					if s == "\r\n" {
						break
					}
				}
				fmt.Fprintf(c, "HTTP/1.1 %d status\r\nContent-Length: %d\r\n\r\n%s", tc.code, tc.n, strings.Repeat("x", tc.n))
			}()
			return a, nil
		})
		if ok != tc.ok || requests != 1 {
			t.Errorf("HTTP %d bytes %d: got %v in %d requests", tc.code, tc.n, ok, requests)
		}
	}
}

func TestRouteDirectDeadline(t *testing.T) {
	old, oldTO := directLookup, *probeTO
	t.Cleanup(func() { directLookup = old; *probeTO = oldTO })
	*probeTO = 150 * time.Millisecond
	directLookup = func(context.Context, string) ([]string, error) {
		return []string{"203.0.113.5", "203.0.113.6", "203.0.113.7"}, nil
	}
	start := time.Now()
	ok := probeDirect(func(ctx context.Context, network, addr string) (net.Conn, error) {
		c, b := net.Pipe()
		go func() { defer b.Close(); io.Copy(io.Discard, b) }()
		return c, nil
	})
	if elapsed := time.Since(start); ok || elapsed > 350*time.Millisecond {
		t.Fatalf("stall: %v in %s", ok, elapsed)
	}
}

func TestRouteConfirmedDirectSkipsUnavailablePool(t *testing.T) {
	c, br := newStubTunnel()
	calls := withDirectStub(t, c, br)
	withTunnelStubs(t, func(string, string) (net.Conn, *bufio.Reader, bool, bool) {
		t.Fatal("confirmed direct path waited on a broken proxy")
		return nil, nil, false, false
	}, func(string, net.Conn, *bufio.Reader, []byte) bool { return false })
	p := &pool{live: []string{"203.0.113.1"}}
	p.preferDirect.Store(true)
	up, _ := connectTarget(p, "rutracker.org", []byte("hello"))
	if up != c || *calls != 1 {
		t.Fatalf("direct result %v, calls %d", up, *calls)
	}
}

func TestRouteHookPublishesDecisionAndRetries(t *testing.T) {
	dir := t.TempDir()
	hook := filepath.Join(dir, "with space.sh")
	sample := routeSample{action: "bridge", path: "proxy", live: 2, total: 5}
	if sample.publish(hook) == nil {
		t.Fatal("lost hook reported success")
	}
	if err := os.WriteFile(hook, []byte("printf '%s\\n' \"$*\" > \"$0.out\"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := sample.publish(hook); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(hook + ".out")
	if err != nil || string(b) != fmt.Sprintf("route %d bridge proxy 2 5\n", os.Getpid()) {
		t.Fatalf("bad hook %q: %v", b, err)
	}
}
