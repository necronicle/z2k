package media

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestExactTLS(t *testing.T) {
	for _, v := range []uint16{tls.VersionTLS12, tls.VersionTLS13, 0} {
		min, max := v, v
		if v == 0 {
			min, max = tls.VersionTLS12, tls.VersionTLS13
		}
		s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/partial" {
				w.Header().Set("Content-Length", "1048576")
			}
			if r.URL.Path == "/error" {
				io.WriteString(w, "<html>blocked</html>")
				return
			}
			jpeg.Encode(w, image.NewRGBA(image.Rect(0, 0, 320, 180)), nil)
		}))
		p := startMediaServer(t, s, "i.ytimg.com", min, max)
		target := Target{Kind: "preview", URL: "https://i.ytimg.com/img", IP: netip.MustParseAddr("192.0.2.4")}
		for _, want := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
			r := p.Measure(context.Background(), target, 0, want)
			if (v == 0 || v == want) != (r.Error == "") || (r.Error == "" && r.TLS != tls.VersionName(want)) {
				t.Fatalf("server %d requested %d: %+v", v, want, r)
			}
		}
		untrusted := Probe{testAddr: p.testAddr, roots: x509.NewCertPool()}
		if r := untrusted.Measure(context.Background(), target, 0, min); r.Error == "" {
			t.Fatal("invalid certificate accepted")
		}
		target.URL = "https://i.ytimg.com/partial"
		if r := p.Measure(context.Background(), target, 0, min); r.Error != "read" {
			t.Fatal(r)
		}
		target.URL = "https://i.ytimg.com/error"
		if r := p.Measure(context.Background(), target, 0, min); r.Error != "content" {
			t.Fatal(r)
		}
	}
}

func TestTrialPortCycle(t *testing.T) {
	var c atomic.Uint32
	seen := map[int]bool{}
	for i := 0; i < 900; i++ {
		port := trialPort(&c)
		if seen[port] || port < 61100 || port > 61999 {
			t.Fatal(i, port)
		}
		seen[port] = true
	}
}

func startMediaServer(t *testing.T, s *httptest.Server, host string, min, max uint16) Probe {
	t.Helper()
	s.Config.ErrorLog = log.New(io.Discard, "", 0)
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := &x509.Certificate{SerialNumber: big.NewInt(1), DNSNames: []string{host}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, pub, key)
	if err != nil {
		t.Fatal(err)
	}
	s.TLS = &tls.Config{MinVersion: min, MaxVersion: max, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
	s.StartTLS()
	t.Cleanup(s.Close)
	roots := x509.NewCertPool()
	roots.AddCert(s.Certificate())
	return Probe{testAddr: s.Listener.Addr().String(), roots: roots}
}

// Googlevideo can serve a sequence of small ranges even if one large
// response stalls at the 16 MiB boundary. A partial range is still a failure.
func TestVideoRanges(t *testing.T) {
	const part = 8 << 20
	const total = 64 << 20
	for _, tc := range []struct {
		name         string
		calls, bytes int
		failure      string
	}{
		{"short", 1, 65536, ""},
		{"short incomplete", 1, 32768, "content"},
		{"full", 4, 32 << 20, ""},
		{"webm", 4, 32 << 20, ""},
		{"shorter file", 3, 2*part + 93, ""},
		{"exact boundary", 2, 2 * part, ""},
		{"tiny file", 1, 0, "content"},
		{"cut near 16 MiB", 2, 2*part - 128, "read"},
		{"cut last", 4, 4*part - 1, "read"},
		{"wrong offset", 2, part, "content"},
		{"repeated first", 2, part, "content"},
		{"ignored range", 1, 0, "content"},
		{"bad signature", 1, 8, "content"},
		{"extra byte", 1, part + 1, "content"},
		{"different size", 2, part, "content"},
		{"different format", 2, part, "content"},
		{"different object", 2, part, "content"},
		{"expired", 2, part, "http"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			short := tc.name == "short" || tc.name == "short incomplete"
			var calls atomic.Int32
			s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				i := int(calls.Add(1)) - 1
				size, start, end := total, i*part, (i+1)*part-1
				if short {
					end = 65535
				}
				switch tc.name {
				case "shorter file":
					size = 2*part + 93
				case "exact boundary":
					size = 2 * part
				case "tiny file":
					size = part
				}
				if i > 0 {
					end = min(end, size-1)
				}
				want := fmt.Sprintf("bytes=%d-%d", start, end)
				if r.Header.Get("Range") != want || r.URL.RequestURI() != "/videoplayback?itag=315" || r.Host != "rr1.googlevideo.com" || r.TLS.Version != tls.VersionTLS13 {
					t.Errorf("part %d: got %q, want %q for the same TLS video", i+1, r.Header.Get("Range"), want)
					w.WriteHeader(416)
					return
				}
				n := min(size, end+1) - start
				status := 206
				etag := "same"
				var buf [32768]byte
				w.Header().Set("Content-Type", "video/mp4")
				if i == 0 {
					copy(buf[4:], "ftyp")
				}
				switch tc.name {
				case "short incomplete":
					n = 32768
				case "webm":
					w.Header().Set("Content-Type", "video/webm")
					if i == 0 {
						copy(buf[:], []byte{0x1a, 0x45, 0xdf, 0xa3})
					}
				case "cut near 16 MiB":
					if i == 1 {
						n -= 128
					}
				case "cut last":
					if i == 3 {
						n--
					}
				case "wrong offset":
					if i == 1 {
						start++
					}
				case "repeated first":
					if i == 1 {
						start, end = 0, part-1
					}
				case "ignored range":
					status = 200
				case "bad signature":
					clear(buf[:])
				case "extra byte":
					n++
				case "different size":
					if i == 1 {
						size++
					}
				case "different format":
					if i == 1 {
						w.Header().Set("Content-Type", "video/webm")
					}
				case "different object":
					if i == 1 {
						etag = "changed"
					}
				case "expired":
					if i == 1 {
						w.WriteHeader(403)
						return
					}
				}
				w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, min(end, size-1), size))
				w.Header().Set("ETag", fmt.Sprintf("%q", etag))
				w.WriteHeader(status)
				for n > 0 {
					wrote, err := w.Write(buf[:min(n, len(buf))])
					if err != nil {
						return
					}
					n -= wrote
				}
			}))
			p := startMediaServer(t, s, "rr1.googlevideo.com", tls.VersionTLS13, tls.VersionTLS13)
			target := Target{Kind: "video", URL: "https://rr1.googlevideo.com/videoplayback?itag=315", IP: netip.MustParseAddr("192.0.2.4"), Pool: "gv_tcp", longVideo: !short}
			got := p.Measure(context.Background(), target, 0, tls.VersionTLS13)
			if int(calls.Load()) != tc.calls || got.Bytes != tc.bytes || got.Error != tc.failure || got.VideoUnavailable() != (tc.name == "expired") {
				t.Fatalf("got %+v in %d requests, want %d bytes %q in %d", got, calls.Load(), tc.bytes, tc.failure, tc.calls)
			}
		})
	}
}

// Each segment opens a new socket. Exercise the on-disk request/receipt
// exchange locally, including stale or inconsistent acknowledgements.
func TestVideoRangeReceipts(t *testing.T) {
	for _, tc := range []struct {
		name    string
		calls   int
		failure string
	}{
		{"all", 4, ""},
		{"missing", 2, "unconfirmed"},
		{"stale", 2, "unconfirmed"},
		{"different key", 2, "unconfirmed"},
		{"different count", 2, "unconfirmed"},
		{"cancel", 2, "cancelled"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			var calls atomic.Int32
			var last atomic.Value
			s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				i := int(calls.Add(1))
				req, err := os.ReadFile(filepath.Join(dir, "request"))
				f := strings.Fields(string(req))
				_, port, _ := net.SplitHostPort(r.RemoteAddr)
				if err != nil || len(f) != 8 || f[3] != port || strings.Join(f[4:], " ") != "192.0.2.4 rr1.googlevideo.com gv_tcp 1" || last.Load() == f[0] {
					t.Errorf("unexpected trial %d, fields=%v err=%v", i, f, err)
					w.WriteHeader(500)
					return
				}
				last.Store(f[0])
				key, n := "googlevideo.com|4", 39
				path := filepath.Join(dir, "receipt")
				if i == 2 {
					switch tc.name {
					case "different key":
						key = "other.com|4"
					case "different count":
						n = 38
					case "cancel":
						cancel()
						return
					case "missing":
						os.Remove(path)
					}
				}
				if i != 2 || (tc.name != "stale" && tc.name != "missing") {
					if err := os.WriteFile(path, []byte(fmt.Sprintf("%s gv_tcp %s 1 %d\n", f[0], key, n)), 0600); err != nil {
						t.Error(err)
					}
				}
				w.Header().Set("Content-Type", "video/mp4")
				w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/67108864", (i-1)*videoPart, i*videoPart-1))
				w.WriteHeader(206)
				var buf [32768]byte
				copy(buf[4:], "ftyp")
				for n := 0; n < videoPart; n += len(buf) {
					if _, err := w.Write(buf[:]); err != nil {
						return
					}
				}
			}))
			p := startMediaServer(t, s, "rr1.googlevideo.com", tls.VersionTLS13, tls.VersionTLS13)
			p.Dir = dir
			target := Target{Kind: "video", URL: "https://rr1.googlevideo.com/videoplayback", IP: netip.MustParseAddr("192.0.2.4"), Pool: "gv_tcp", longVideo: true}
			got := p.Measure(ctx, target, 1, tls.VersionTLS13)
			if int(calls.Load()) != tc.calls {
				t.Fatalf("got %d requests, result %+v", calls.Load(), got)
			}
			if tc.failure == "cancelled" {
				if got.Error == "" || ctx.Err() == nil || got.Bytes != videoPart {
					t.Fatal(got)
				}
			} else if got.Error != tc.failure || got.Bytes != videoPart*tc.calls {
				t.Fatal(got)
			}
			if got.Error == "" && (got.Count != 39 || got.Key != "googlevideo.com|4" || got.Duration <= 0) {
				t.Fatal(got)
			}
			if _, err := os.Stat(filepath.Join(dir, "request")); !os.IsNotExist(err) {
				t.Fatal("request leaked")
			}
		})
	}
}
