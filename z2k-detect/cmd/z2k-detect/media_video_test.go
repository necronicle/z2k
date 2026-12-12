package main

import (
	"context"
	"crypto/tls"
	"github.com/necronicle/z2k/z2k-detect/internal/media"
	"net/netip"
	"testing"
	"time"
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
