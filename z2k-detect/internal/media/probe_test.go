package media

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"image"
	"image/jpeg"
	"io"
	"log"
	"math/big"
	"net/http"
	"net/http/httptest"
	"net/netip"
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
		s.Config.ErrorLog = log.New(io.Discard, "", 0)
		pub, key, err := ed25519.GenerateKey(rand.Reader)
		if err != nil {
			t.Fatal(err)
		}
		cert := &x509.Certificate{SerialNumber: big.NewInt(1), DNSNames: []string{"i.ytimg.com"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
		der, err := x509.CreateCertificate(rand.Reader, cert, cert, pub, key)
		if err != nil {
			t.Fatal(err)
		}
		s.TLS = &tls.Config{MinVersion: min, MaxVersion: max, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
		s.StartTLS()
		defer s.Close()
		roots := x509.NewCertPool()
		roots.AddCert(s.Certificate())
		p := Probe{testAddr: s.Listener.Addr().String(), roots: roots}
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
