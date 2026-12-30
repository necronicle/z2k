package media

import (
	"context"
	"crypto/tls"
	"net/netip"
	"testing"
	"time"
)

func TestMatrix(t *testing.T) {
	a := netip.MustParseAddr("192.0.2.1")
	b := netip.MustParseAddr("192.0.2.2")
	s := Search{First: 1, Count: 3, Budget: 1 << 20, Groups: [][]Target{{{Pool: "yt_tcp", IP: a}}, {{Pool: "yt_tcp", IP: b}}}}
	s.Measure = func(_ context.Context, target Target, n int, v uint16) Result {
		r := Result{Count: 3, Key: "ytimg.com|4", Duration: time.Second, TLS: tls.VersionName(v), Bytes: 100}
		if !(n == 2 && target.IP == b || n == 1 && (target.IP == a) == (v == tls.VersionTLS12)) {
			r.Error = "content"
		}
		return r
	}
	got := s.Run(context.Background())
	if got.Winner != 2 || got.IP != b.String() || len(got.Attempts) != 8 {
		t.Fatal(got)
	}
	s.Groups = s.Groups[:1]
	if got = s.Run(context.Background()); got.Winner != 0 {
		t.Fatal(got)
	}
	s.Budget = 1
	if got = s.Run(context.Background()); got.Status != "incomplete" {
		t.Fatal(got)
	}
}

func TestUnreachableAddressAndRanking(t *testing.T) {
	a, b := netip.MustParseAddr("192.0.2.1"), netip.MustParseAddr("192.0.2.2")
	s := Search{Count: 3, Current: 2, Budget: 1 << 20, Groups: [][]Target{{{Pool: "yt_tcp", IP: a}}, {{Pool: "yt_tcp", IP: b}}}}
	fail := false
	s.Measure = func(_ context.Context, target Target, n int, v uint16) Result {
		if target.IP == a {
			return Result{Error: "unconfirmed"}
		}
		r := Result{Key: "ytimg.com|4", Count: 3, Duration: time.Duration(95+n*5) * time.Millisecond, TLS: tls.VersionName(v)}
		if fail && n == 2 {
			r.Error = "timeout"
		}
		return r
	}
	if got := s.Run(context.Background()); got.Winner != 2 || got.IP != b.String() {
		t.Fatal(got)
	}
	fail = true
	if got := s.Run(context.Background()); got.Status != "unconfirmed" || got.Winner != 0 {
		t.Fatal(got)
	}
}
func TestLossAndPoolChange(t *testing.T) {
	s := Search{Count: 2, Budget: 1 << 20, Groups: [][]Target{{{Pool: "quic"}}}}
	calls := 0
	s.Measure = func(_ context.Context, target Target, n int, v uint16) Result {
		if v != tls.VersionTLS13 {
			t.Fatal("HTTP/3 must use TLS 1.3")
		}
		r := Result{Key: "youtube.com|6", Count: 2, Duration: time.Duration(n) * time.Millisecond, TLS: tls.VersionName(v)}
		if n == 1 {
			calls++
			if calls > 1 {
				r.Error = "timeout"
			}
		}
		return r
	}
	if got := s.Run(context.Background()); got.Winner != 2 {
		t.Fatal(got)
	}
	s.Count = 3
	if got := s.Run(context.Background()); got.Status != "unconfirmed" || got.Winner != 0 {
		t.Fatal(got)
	}
}

func TestDeferredReceiptRetry(t *testing.T) {
	s := Search{Count: 3, Budget: 1 << 20, Groups: [][]Target{{{Pool: "yt_tcp", IP: netip.MustParseAddr("192.0.2.15")}}}}
	calls := map[int]int{}
	s.Measure = func(_ context.Context, _ Target, n int, v uint16) Result {
		calls[n]++
		if n == 1 && calls[3] == 0 {
			return Result{Error: "unconfirmed"}
		}
		return Result{Key: "ytimg.com|4", Count: 3, Duration: time.Duration(n) * time.Millisecond, TLS: tls.VersionName(v)}
	}
	got := s.Run(context.Background())
	if got.Winner != 1 || len(got.Attempts) != 10 || got.Attempts[3].Strategy != 1 || len(got.Attempts[3].Results) != 2 || calls[2] != 6 || calls[3] != 6 {
		t.Fatal(got, calls)
	}
}

func TestLockedSelection(t *testing.T) {
	for _, tc := range []struct {
		name     string
		oldMS    int
		errors   []string
		status   string
		attempts int
	}{
		{"tie", 100, nil, "retained", 6},
		{"noise", 110, nil, "retained", 6},
		{"slower challenger", 90, nil, "retained", 6},
		{"faster challenger", 130, nil, "improved", 6},
		{"temporary timeout", 130, []string{"timeout"}, "retained", 5},
		{"failed twice", 130, []string{"timeout", "read"}, "improved", 5},
		{"invalid content", 130, []string{"content"}, "retained", 4},
		{"missing receipt", 130, []string{"timeout", "unconfirmed", "unconfirmed"}, "incomplete", 5},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := Search{Count: 2, Current: 2, Locked: true, Budget: 100000, Groups: [][]Target{{{Pool: "rkn_tcp", IP: netip.MustParseAddr("192.0.2.1")}}}}
			index := 0
			s.Measure = func(_ context.Context, _ Target, n int, v uint16) Result {
				r := Result{Count: 2, Key: "instagram.com|4", TLS: tls.VersionName(v), Duration: 100 * time.Millisecond}
				if n == 2 {
					r.Duration = time.Duration(tc.oldMS) * time.Millisecond
					if index < len(tc.errors) {
						r.Error = tc.errors[index]
					}
					index++
				}
				return r
			}
			got := s.Run(context.Background())
			if got.Status != tc.status || len(got.Attempts) != tc.attempts || (got.Status == "improved" && got.Winner != 1) || (got.Status == "retained" && got.Winner != 2) {
				t.Fatal(got)
			}
		})
	}
}

func TestFirstPassCountsForMedian(t *testing.T) {
	// The incumbent ranks fourth initially. Its two repeats alone would
	// beat the challenger, but the full medians are 150 vs 100 ms.
	times := map[int][3]int{1: {80, 100, 200}, 2: {90, 300, 300}, 3: {100, 300, 300}, 4: {500, 50, 150}}
	calls := map[int]int{}
	s := Search{Count: 4, Current: 4, Locked: true, Budget: 100000, Groups: [][]Target{{{Kind: "preview", Pool: "yt_tcp", IP: netip.MustParseAddr("192.0.2.1"), URL: "first.jpg"}}}}
	s.Measure = func(_ context.Context, target Target, n int, v uint16) Result {
		round := calls[n] / 2
		if round > 2 || (target.URL != "first.jpg") != (round == 2) {
			t.Fatalf("unexpected round %d or image %s", round, target.URL)
		}
		calls[n]++
		return Result{Count: 4, Key: "ytimg.com|4", TLS: tls.VersionName(v), Duration: time.Duration(times[n][round]) * time.Millisecond}
	}
	got := s.Run(context.Background())
	if got.Status != "improved" || got.Winner != 1 || len(got.Attempts) != 12 {
		t.Fatal(got)
	}
	for n := 1; n <= 4; n++ {
		if calls[n] != 6 {
			t.Fatal(calls)
		}
	}
}

func TestRequiredTLSVersions(t *testing.T) {
	for _, pool := range []string{"yt_tcp", "gv_tcp", "quic", "rkn_tcp"} {
		t.Run(pool, func(t *testing.T) {
			target := Target{Pool: pool}
			both := pool == "yt_tcp" || pool == "gv_tcp"
			for _, fail := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
				s := Search{Count: 1, Groups: [][]Target{{target}}, Budget: 4096}
				calls := map[uint16]int{}
				s.Measure = func(_ context.Context, _ Target, _ int, v uint16) Result {
					calls[v]++
					r := Result{Key: "test.com|4", Count: 1, Duration: time.Second, TLS: tls.VersionName(v)}
					if v == fail {
						r.Error = "timeout"
					}
					return r
				}
				got := s.Run(context.Background())
				if (got.Winner == 1) != (!both && fail == tls.VersionTLS12) || (!both && calls[tls.VersionTLS12] != 0) {
					t.Fatal(fail, got, calls)
				}
			}
		})
	}
}

func TestPreviewLockedAddressChange(t *testing.T) {
	a, b := netip.MustParseAddr("192.0.2.1"), netip.MustParseAddr("192.0.2.2")
	for _, tc := range []struct{ reason, status string }{{"timeout", "improved"}, {"unconfirmed", "retained"}, {"connect", "retained"}} {
		s := Search{Count: 1, Current: 1, Locked: true, Budget: 100000, Groups: [][]Target{{{Pool: "yt_tcp", Kind: "preview", IP: a}}, {{Pool: "yt_tcp", Kind: "preview", IP: b}}}}
		s.Measure = func(_ context.Context, target Target, n int, v uint16) Result {
			r := Result{Count: 1, Key: "ytimg.com|4", Duration: time.Second, TLS: tls.VersionName(v)}
			if target.IP == a {
				r.Error = tc.reason
			}
			return r
		}
		got := s.Run(context.Background())
		if got.Status != tc.status || got.Winner != 1 || (tc.status == "improved" && got.IP != b.String()) {
			t.Fatal(tc, got)
		}
	}
}
func TestNoSocketIsNotMissingReceipt(t *testing.T) {
	s := Search{Count: 3, Locked: true, Current: 1, Budget: 10000, Groups: [][]Target{{{Pool: "yt_tcp"}}}}
	s.Measure = func(context.Context, Target, int, uint16) Result { return Result{Error: "connect"} }
	got := s.Run(context.Background())
	if got.Status != "connect" || got.Winner != 0 || len(got.Attempts[0].Results) != 1 {
		t.Fatal(got)
	}
}

// Strategy 1 wins every handshake and short load. Only a longer
// transfer exposes the slow stream or a disconnect after the first 8 MiB.
func TestVideoFinalists(t *testing.T) {
	for _, tc := range []struct {
		name    string
		problem string
		want    int
		status  string
		tries   int
	}{
		{"late slowdown", "", 2, "improved", 1},
		{"noise below ten percent", "tie", 1, "retained", 1},
		{"two late failures", "read", 2, "improved", 2},
		{"one late failure", "once", 1, "retained", 2},
		{"no receipt on lock recheck", "no-recheck", 0, "incomplete", 2},
		{"incomparable video sizes", "changed", 0, "unconfirmed", 1},
		{"expired resource", "http", 0, "pending-resource", 1},
		{"missing receipt", "unconfirmed", 0, "unconfirmed", 1},
		{"all disconnected", "all", 0, "no-confirmed-pair", 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			target := Target{Kind: "video", Pool: "gv_tcp", IP: netip.MustParseAddr("192.0.2.14"), URL: "https://rr1.googlevideo.com/videoplayback"}
			s := Search{Current: 1, Locked: true, Count: 5, Groups: [][]Target{{target}}, Budget: 192 << 20}
			calls := map[int]int{}
			s.Measure = func(_ context.Context, got Target, n int, v uint16) Result {
				if got.IP != target.IP || got.URL != target.URL || got.Pool != target.Pool {
					t.Fatal("changed stream")
				}
				calls[n]++
				r := Result{Key: "googlevideo.com|4", Count: 5, TLS: tls.VersionName(v), Duration: time.Duration(10*n) * time.Millisecond, Bytes: 65536}
				if !got.longVideo {
					return r
				}
				if v != tls.VersionTLS13 || n > 3 {
					t.Fatalf("unexpected long load %d %d", n, v)
				}
				r.Duration = time.Duration(n) * time.Second
				r.Bytes = 32 << 20
				if tc.problem == "all" {
					r.Bytes = 8 << 20
					r.Error = "read"
					return r
				}
				if n == 1 {
					r.Duration = 10 * time.Second
					switch tc.problem {
					case "tie":
						r.Duration = 2200 * time.Millisecond
					case "changed":
						r.Bytes = 16 << 20
					case "no-recheck":
						r.Error = "read"
						if calls[n] == 8 {
							r.Error = "unconfirmed"
						}
						r.Bytes = 8 << 20
					case "once":
						if calls[n] == 7 {
							r.Error = "read"
							r.Bytes = 8 << 20
						}
					case "http":
						r.Status = 403
						r.Error = "http"
						r.Bytes = 0
					case "read", "unconfirmed":
						r.Error = tc.problem
						r.Bytes = 8 << 20
					}
				}
				return r
			}
			got := s.Run(context.Background())
			if got.Status != tc.status || got.Winner != tc.want || calls[1] != 6+tc.tries || calls[4] != 2 || calls[5] != 2 {
				t.Fatalf("status %s winner %d calls %v", got.Status, got.Winner, calls)
			}
		})
	}
}

func TestSegmentedVideoScopeAndBudget(t *testing.T) {
	for _, tc := range []struct {
		pool, kind string
		budget     int
		want       string
		loads      int
	}{
		{"gv_tcp", "video", 192 << 20, "confirmed", 4},
		{"gv_tcp", "video", 10 << 20, "incomplete", 0},
		{"gv_tcp", "video", 34 << 20, "incomplete", 1},
		{"gv_tcp", "domain", 3 << 20, "confirmed", 0},
		{"quic", "video", 3 << 20, "confirmed", 0},
		{"yt_tcp", "site", 3 << 20, "confirmed", 0},
	} {
		s := Search{Current: 5, Count: 5, Groups: [][]Target{{{Kind: tc.kind, Pool: tc.pool, IP: netip.MustParseAddr("2001:db8::1")}}}, Budget: tc.budget}
		long := map[int]int{}
		s.Measure = func(_ context.Context, g Target, n int, v uint16) Result {
			r := Result{Count: 5, Key: "test.com|6", TLS: tls.VersionName(v), Bytes: 65536, Duration: time.Duration(n) * time.Millisecond}
			if g.longVideo {
				long[n]++
				r.Duration = time.Duration(6-n) * time.Second
				r.Bytes = 32 << 20
			}
			return r
		}
		got := s.Run(context.Background())
		if got.Status != tc.want || len(long) != tc.loads || long[4] != 0 || (tc.loads == 4 && got.Winner != 5) || (tc.want == "incomplete" && got.Winner != 0) {
			t.Fatalf("%+v -> %s %d calls %v", tc, got.Status, got.Winner, long)
		}
	}
}
