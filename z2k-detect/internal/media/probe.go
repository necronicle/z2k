// Package media measures public media endpoints. A probe never writes rotator state.
package media

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image/jpeg"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

const (
	videoSample = 64 << 10
	videoStream = 32 << 20
	videoPart   = 8 << 20
)

type Target struct {
	URL, Kind, Pool string
	IP              netip.Addr
	longVideo       bool // Set only for TCP video finalists.
}
type Result struct {
	Requested     string
	TLS           string
	Status, Bytes int
	Duration      time.Duration
	Error         string
	Cause         string `json:",omitempty"`
	Key           string
	Count         int
}

type Probe struct {
	Dir      string
	roots    *x509.CertPool
	testAddr string
}

// Domain tests use a fixed HTTPS root, never a caller-supplied URL.
func ValidDomain(host string) bool {
	if len(host) > 253 || !strings.Contains(host, ".") {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, c := range label {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
				return false
			}
		}
	}
	suffix := host[strings.LastIndexByte(host, '.')+1:]
	return len(suffix) >= 2 && suffix[0] >= 'a' && suffix != "local" && suffix != "localhost" && suffix != "internal" && suffix != "lan" && suffix != "home" && suffix != "arpa"
}

func PublicDomainIP(ip netip.Addr) bool {
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Is4In6() {
		return false
	}
	if ip.Is6() {
		return ip.As16()[0]&0xe0 == 0x20 && !netip.MustParsePrefix("2001:db8::/32").Contains(ip) && !netip.MustParsePrefix("2002::/16").Contains(ip)
	}
	a := ip.As4()
	return a[0] != 0 && a[0] < 224 && !(a[0] == 100 && a[1] >= 64 && a[1] <= 127) &&
		!(a[0] == 198 && (a[1] == 18 || a[1] == 19 || a[1] == 51 && a[2] == 100)) &&
		!(a[0] == 192 && a[1] == 0 && (a[2] == 0 || a[2] == 2)) && !(a[0] == 203 && a[1] == 0 && a[2] == 113)
}

func (t Target) validate() (*url.URL, error) {
	u, e := url.Parse(t.URL)
	if e != nil || u.Scheme != "https" || u.User != nil || u.Port() != "" || u.Fragment != "" || !t.IP.IsGlobalUnicast() || t.IP.IsPrivate() || t.IP.Is4In6() {
		return nil, errors.New("invalid target")
	}
	h := u.Hostname()
	valid := false
	switch t.Kind {
	case "domain":
		valid = ValidDomain(h) && PublicDomainIP(t.IP) && t.URL == "https://"+h+"/"
	case "site":
		valid = h == "www.youtube.com" || h == "youtube.com"
	case "preview":
		valid = h == "i.ytimg.com"
	case "video":
		valid = validVideoURL(u)
	case "instagram":
		valid = h == "www.instagram.com" || h == "instagram.com"
	case "api", "mobile":
		valid = h == "i.instagram.com"
	case "photo":
		valid = strings.HasSuffix(h, ".cdninstagram.com") || strings.HasSuffix(h, ".fbcdn.net")
	}
	if !valid || strings.ContainsAny(h, " \t\n") {
		return nil, errors.New("unsupported resource")
	}
	return u, nil
}

var nextPort atomic.Uint32

// 137 is coprime to 900. Visit each port once before wrapping, rather
// than colliding with a whole contiguous block from an earlier process.
func trialPort(cursor *atomic.Uint32) int {
	return 61100 + int(cursor.Add(137)%900)
}

// Reserve a trial only for this source address, port and destination. The
// UDP socket is used solely for local route selection, no datagram is sent.
func (p Probe) trial(ctx context.Context, t Target, host, addr string, strategy int) (net.Dialer, string, error) {
	var d net.Dialer
	if strategy == 0 {
		return d, "", nil
	}
	if p.Dir == "" || strategy < 1 {
		return d, "", errors.New("no trial directory")
	}
	route, err := d.DialContext(ctx, "udp", addr)
	if err != nil {
		return d, "", err
	}
	local := route.LocalAddr().(*net.UDPAddr).IP
	route.Close()
	var token [16]byte
	if _, err = rand.Read(token[:]); err != nil {
		return d, "", err
	}
	id := hex.EncodeToString(token[:])
	nextPort.CompareAndSwap(0, 1+uint32(token[0])*3)
	port := trialPort(&nextPort)
	d.LocalAddr = &net.TCPAddr{IP: local, Port: port}
	req := filepath.Join(p.Dir, "request")
	line := fmt.Sprintf("%s %d %s %d %s %s %s %d\n", id, time.Now().Unix()+15, local, port, t.IP, host, t.Pool, strategy)
	if err = os.WriteFile(req+".new", []byte(line), 0644); err == nil {
		if err = os.Chmod(req+".new", 0644); err == nil {
			err = os.Rename(req+".new", req)
		}
	}
	return d, id, err
}

func (p Probe) Measure(ctx context.Context, t Target, strategy int, version uint16) (r Result) {
	start := time.Now()
	defer func() { r.Duration = time.Since(start) }()
	limit := 3500 * time.Millisecond
	var stream *videoTransfer
	if t.longVideo {
		if t.Kind != "video" || t.Pool != "gv_tcp" {
			return Result{Error: "invalid"}
		}
		limit = 40 * time.Second
		stream = &videoTransfer{limit: videoStream}
	}
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	for {
		// Each range opens a fresh connection, so the engine must confirm
		// the requested strategy on each one. Keep one deadline for all.
		var part Result
		for tries := 0; ; tries++ {
			part = p.measureOnce(ctx, t, strategy, version, stream)
			if part.Error != "bind" || strategy == 0 || tries >= 31 || ctx.Err() != nil {
				break
			}
		}
		if stream == nil {
			return part
		}
		part.Bytes += r.Bytes
		if r.Key != "" && part.Key != "" && (part.Key != r.Key || part.Count != r.Count) {
			part.Error, part.Cause = "unconfirmed", "receipt"
		}
		if part.Error != "" || part.Bytes >= stream.limit {
			return part
		}
		r = part
		stream.offset = r.Bytes
	}
}

func (p Probe) measureOnce(ctx context.Context, t Target, strategy int, version uint16, stream *videoTransfer) (r Result) {
	r.Requested = tls.VersionName(version)
	u, err := t.validate()
	if err != nil || (version != tls.VersionTLS12 && version != tls.VersionTLS13) {
		r.Error = "invalid"
		return
	}
	addr := net.JoinHostPort(t.IP.String(), "443")
	if p.testAddr != "" {
		addr = p.testAddr
	}
	d, id, err := p.trial(ctx, t, u.Hostname(), addr, strategy)
	if err != nil {
		r.Error = "setup"
		return
	}
	if strategy > 0 {
		defer func() {
			os.Remove(filepath.Join(p.Dir, "request"))
			// A failed socket never delivered a ClientHello to the engine.
			if r.Error == "connect" || r.Error == "bind" || r.Error == "setup" {
				return
			}
			b, err := os.ReadFile(filepath.Join(p.Dir, "receipt"))
			f := strings.Fields(string(b))
			if err != nil || len(f) != 5 || f[0] != id || f[1] != t.Pool || f[3] != strconv.Itoa(strategy) {
				r.Cause = r.Error
				r.Error = "unconfirmed"
				return
			}
			r.Key = f[2]
			r.Count, _ = strconv.Atoi(f[4])
			if r.Count < strategy {
				r.Cause = r.Error
				r.Error = "unconfirmed"
			}
		}()
	}
	tr := &http.Transport{DisableKeepAlives: true, DisableCompression: true, MaxResponseHeaderBytes: 32768,
		DialContext:     func(c context.Context, network, _ string) (net.Conn, error) { return d.DialContext(c, network, addr) },
		TLSClientConfig: &tls.Config{RootCAs: p.roots, ServerName: u.Hostname(), MinVersion: version, MaxVersion: version}}
	defer tr.CloseIdleConnections()
	req, err := http.NewRequestWithContext(ctx, "GET", t.URL, nil)
	if err != nil {
		r.Error = "invalid"
		return
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (compatible; z2k media check)")
	if stream != nil {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", stream.offset, stream.end()))
	} else if t.Kind == "video" {
		req.Header.Set("Range", fmt.Sprintf("bytes=0-%d", videoSample-1))
	}
	var transport http.RoundTripper = tr
	if t.Pool == "quic" {
		var bind *net.UDPAddr
		if local, ok := d.LocalAddr.(*net.TCPAddr); ok {
			bind = &net.UDPAddr{IP: local.IP, Port: local.Port}
		}
		network := "udp4"
		if t.IP.Is6() {
			network = "udp6"
		}
		socket, e := net.ListenUDP(network, bind)
		if e != nil {
			r.Error = "setup"
			if errors.Is(e, syscall.EADDRINUSE) {
				r.Error = "bind"
			}
			return
		}
		defer socket.Close()
		h3 := &http3.Transport{TLSClientConfig: tr.TLSClientConfig, DisableCompression: true,
			MaxResponseHeaderBytes: 32768,
			Dial: func(ctx context.Context, _ string, tc *tls.Config, qc *quic.Config) (*quic.Conn, error) {
				return quic.DialEarly(ctx, socket, &net.UDPAddr{IP: t.IP.AsSlice(), Port: 443}, tc, qc)
			}}
		defer h3.Close()
		transport = h3
	}
	resp, err := transport.RoundTrip(req)
	if err != nil {
		r.Error = "transport"
		var op *net.OpError
		switch {
		case errors.Is(err, syscall.EADDRINUSE):
			r.Error = "bind"
		case errors.As(err, &op) && op.Op == "dial":
			r.Error = "connect"
		case ctx.Err() != nil:
			r.Error = "timeout"
		}
		return
	}
	defer resp.Body.Close()
	r.Status = resp.StatusCode
	if resp.TLS == nil || resp.TLS.Version != version || (t.Pool == "quic" && resp.ProtoMajor != 3) {
		r.Error = "version"
		return
	}
	r.TLS = tls.VersionName(version)
	// This redirect checks only the mobile host, not authenticated API access.
	if t.Kind == "mobile" {
		if r.Status != 301 || resp.Header.Get("Location") != "https://i.instagram.com/robots.txt/" {
			r.Error = "mobile-host"
		}
		return
	}
	if r.Status != 200 && !(r.Status == 206 && t.Kind == "video") {
		r.Error = "http"
		return
	}
	limit := 262144
	if t.Kind == "site" || t.Kind == "instagram" || t.Kind == "domain" {
		limit = 98304
	}
	if stream != nil {
		r.Bytes, r.Error = stream.readPart(resp)
		return
	}
	if t.Kind == "video" {
		limit = videoSample
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, int64(limit)+1))
	r.Bytes = len(body)
	if err != nil {
		r.Error = "read"
		return
	}
	if !content(t.Kind, resp, body) {
		r.Error = "content"
	}
	return
}

func content(kind string, resp *http.Response, b []byte) bool {
	typ := strings.ToLower(resp.Header.Get("Content-Type"))
	switch kind {
	case "domain":
		html := bytes.ToLower(b)
		return strings.TrimSpace(strings.SplitN(typ, ";", 2)[0]) == "text/html" && (bytes.Contains(html, []byte("<html")) || bytes.Contains(html, []byte("<!doctype html"))) && (bytes.Contains(html, []byte("<body")) || bytes.Contains(html, []byte("<title")))
	case "preview", "photo":
		if kind == "photo" && (typ == "image/png" || typ == "image/webp") {
			return staticImage(b)
		}
		if len(b) > 262144 || !bytes.HasSuffix(b, []byte{0xff, 0xd9}) {
			return false
		}
		c, err := jpeg.DecodeConfig(bytes.NewReader(b))
		if err != nil || c.Width < 64 || c.Height < 36 || c.Width > 2048 || c.Height > 2048 {
			return false
		}
		if kind == "preview" && (c.Width != 320 || c.Height != 180) {
			return false
		}
		_, err = jpeg.Decode(bytes.NewReader(b))
		return err == nil
	case "site", "instagram":
		if !strings.HasPrefix(typ, "text/html") {
			return false
		}
		if kind == "site" {
			return bytes.Contains(b, []byte("ytcfg.set(")) || bytes.Contains(b, []byte("ytInitialData"))
		}
		return bytes.Contains(b, []byte("instagram.com")) && bytes.Contains(b, []byte("Instagram"))
	case "api":
		var status struct {
			Status string `json:"status"`
		}
		return strings.HasPrefix(typ, "application/json") && json.Unmarshal(b, &status) == nil && status.Status == "ok"
	case "video":
		size, ok := strings.CutPrefix(resp.Header.Get("Content-Range"), "bytes 0-65535/")
		total, err := strconv.ParseUint(size, 10, 64)
		return ok && err == nil && total >= videoSample && resp.StatusCode == 206 && len(b) == videoSample && videoSignature(typ, b)
	}
	return false
}

func videoSignature(typ string, b []byte) bool {
	mime, _, _ := strings.Cut(typ, ";")
	return len(b) >= 8 && ((mime == "video/mp4" && string(b[4:8]) == "ftyp") ||
		(mime == "video/webm" && bytes.HasPrefix(b, []byte{0x1a, 0x45, 0xdf, 0xa3})))
}

// A single large HTTP response may be cut off even when consecutive
// media requests play normally. Validate every range and its object before
// advancing. Only the first range has a media signature at its start.
type videoTransfer struct {
	offset, limit        int
	size                 uint64
	mime, etag, modified string
}

func (s *videoTransfer) end() int {
	return min(s.offset+videoPart, s.limit) - 1
}

func (s *videoTransfer) readPart(resp *http.Response) (int, string) {
	span, total, ok := strings.Cut(resp.Header.Get("Content-Range"), "/")
	size, err := strconv.ParseUint(total, 10, 64)
	if !ok || err != nil || size <= videoPart || resp.StatusCode != http.StatusPartialContent {
		return 0, "content"
	}
	mime, _, _ := strings.Cut(strings.ToLower(resp.Header.Get("Content-Type")), ";")
	etag, modified := resp.Header.Get("ETag"), resp.Header.Get("Last-Modified")
	if s.offset == 0 {
		s.limit = int(min(size, uint64(videoStream)))
		s.size, s.mime, s.etag, s.modified = size, mime, etag, modified
	} else if size != s.size || mime != s.mime || etag != s.etag || modified != s.modified {
		return 0, "content"
	}
	if span != fmt.Sprintf("bytes %d-%d", s.offset, s.end()) {
		return 0, "content"
	}
	want, n := s.end()-s.offset+1, 0
	if s.offset == 0 {
		var head [8]byte
		n, err = io.ReadFull(resp.Body, head[:])
		if err != nil {
			return n, "read"
		}
		if !videoSignature(mime, head[:]) {
			return n, "content"
		}
	}
	count, err := io.Copy(io.Discard, io.LimitReader(resp.Body, int64(want-n+1)))
	n += int(count)
	if err != nil || n < want {
		return n, "read"
	}
	if n != want {
		return n, "content"
	}
	return n, ""
}
