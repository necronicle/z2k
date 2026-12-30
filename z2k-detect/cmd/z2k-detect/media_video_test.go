package main

import (
	"context"
	"crypto/tls"
	"net/netip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/necronicle/z2k/z2k-detect/internal/media"
)

func TestVideoRenewDuringSelection(t *testing.T) {
	a := media.Target{Kind: "video", IP: netip.MustParseAddr("192.0.2.1"), Pool: "quic"}
	b := a
	b.IP = netip.MustParseAddr("192.0.2.2")
	for _, redirect := range []int{1, 11, 21, 26} {
		calls, refresh := 0, 0
		s := media.Search{Groups: [][]media.Target{{a}}, Count: 20, Current: 11, Locked: true, Budget: 32 << 20}
		s.Measure = func(_ context.Context, item media.Target, n int, v uint16) media.Result {
			calls++
			if calls == redirect {
				return media.Result{Status: 302, Error: "http"}
			}
			if (calls > redirect) != (item.IP == b.IP) {
				t.Fatal("mixed endpoints")
			}
			return media.Result{Key: "googlevideo.com|4", Count: 20, Status: 206, Bytes: 65536, TLS: tls.VersionName(v), Duration: time.Duration(n) * time.Millisecond}
		}
		got := runSearch(context.Background(), s, func() (media.Target, error) { refresh++; return b, nil })
		if got.Winner != 1 || got.IP != b.IP.String() || got.Status != "improved" || refresh != 1 || len(got.Attempts) != 28 {
			t.Fatalf("at %d: %s winner=%d attempts=%d", redirect, got.Status, got.Winner, len(got.Attempts))
		}
		for _, trial := range got.Attempts {
			if trial.IP != b.IP.String() {
				t.Fatal("mixed rounds")
			}
		}
	}
}
func TestVideoRenewLimits(t *testing.T) {
	a := media.Target{Kind: "video", IP: netip.MustParseAddr("192.0.2.1"), Pool: "quic"}
	for _, tc := range []struct{ budget, want int }{{1, 0}, {2, 1}, {100, 2}} {
		refresh := 0
		s := media.Search{Groups: [][]media.Target{{a}}, Count: 20, Budget: tc.budget, Measure: func(context.Context, media.Target, int, uint16) media.Result {
			return media.Result{Status: 302, Bytes: 1, Error: "http"}
		}}
		got := runSearch(context.Background(), s, func() (media.Target, error) { refresh++; return a, nil })
		if got.Winner != 0 || got.Status != "pending-resource" || refresh != tc.want {
			t.Fatal(got, refresh)
		}
	}
}
func TestVideoControlRestart(t *testing.T) {
	a := media.Target{Kind: "video", Pool: "gv_tcp", URL: "old"}
	b := a
	b.URL = "new"
	calls := 0
	probe := func(_ context.Context, item media.Target, n int, v uint16) media.Result {
		calls++
		if item.URL == "old" && v == tls.VersionTLS13 {
			return media.Result{Error: "http", Status: 302}
		}
		return media.Result{Status: 206, TLS: tls.VersionName(v), Bytes: 65536}
	}
	got := controlResults(context.Background(), []media.Target{a}, probe, 0, func() (media.Target, error) { return b, nil })
	if calls != 4 || len(got) != 2 || got[0].TLS != "TLS 1.2" || got[1].TLS != "TLS 1.3" {
		t.Fatal(got, calls)
	}
	got = controlResults(context.Background(), []media.Target{a}, probe, 0, func() (media.Target, error) { return a, nil })
	if len(got) != 1 || got[0].Error != "pending-resource" || calls != 10 {
		t.Fatal(got, calls)
	}
}

func TestVideoWinnerMetrics(t *testing.T) {
	// The nightly job compares its short controls with this latency.
	// The transfer rate must use the stream, even on 32-bit routers.
	w := media.Selection{Winner: 3, IP: "192.0.2.1"}
	add := func(n, round, bytes, ms int) {
		w.Attempts = append(w.Attempts, media.Attempt{Strategy: n, IP: w.IP, Round: round,
			Results: []media.Result{{Bytes: bytes, Duration: time.Duration(ms) * time.Millisecond}}})
	}
	add(3, 0, 65536, 125)
	add(1, 2, 65536, 500)
	add(3, 1, 65536, 250)
	add(3, 2, 65536, 175)
	if ms, rate := winnerMetrics(w); ms != 250 || rate != 256 {
		t.Fatal(ms, rate)
	}
	add(3, 3, 32<<20, 4000)
	add(2, 3, 32<<20, 6000)
	if ms, rate := winnerMetrics(w); ms != 250 || rate != 8192 {
		t.Fatal(ms, rate)
	}
}

func TestVideoStopWhileReading(t *testing.T) {
	dir := t.TempDir()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	go watchMediaStop(ctx, cancel, dir)
	if err := os.WriteFile(filepath.Join(dir, "stop"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	<-ctx.Done()
	if ctx.Err() != context.Canceled {
		t.Fatal("ongoing read ignored the stop file")
	}
}
