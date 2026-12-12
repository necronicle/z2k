package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"syscall"
	"time"

	"github.com/necronicle/z2k/mtproxy-client/internal/relayquic"
)

const (
	relayName    = "85.192.60.175.nip.io"
	primaryRelay = "85.192.60.175:443"
	reserveRelay = "109.120.146.246:443"
)

type relayPath struct {
	address string
	mode    string
}

var relayPaths = []relayPath{
	{primaryRelay, "default"}, {primaryRelay, "short-tls13"}, {primaryRelay, "tls12"}, {primaryRelay, "quic"},
	{reserveRelay, "default"}, {reserveRelay, "short-tls13"}, {reserveRelay, "tls12"}, {reserveRelay, "quic"},
}

type relayPreference struct {
	sync.Mutex
	path  relayPath
	until time.Time
}

var officialRelay relayPreference

// A successful handshake can be followed by a silent data path. Try the
// other IP first on reconnect, retaining the original as a fallback.
func (path relayPath) alternate() relayPath {
	switch path.address {
	case primaryRelay:
		return relayPath{reserveRelay, "default"}
	case reserveRelay:
		return relayPath{primaryRelay, "default"}
	default:
		return path
	}
}

func (p *relayPreference) readTimeout(failed relayPath) {
	p.Lock()
	defer p.Unlock()
	if p.path.address != failed.address {
		return
	}
	p.path = failed.alternate()
	p.until = time.Now().Add(5 * time.Minute)
	log.Printf("[tunnel] read timeout on %s, next attempt via %s", failed.address, p.path.address)
}

func (p *relayPreference) try(ctx context.Context, attempt func(relayPath) error) error {
	p.Lock()
	preferred := p.path
	if time.Now().After(p.until) {
		preferred = relayPaths[0]
	}
	p.Unlock()
	paths := []relayPath{preferred}
	for _, option := range relayPaths {
		if option != preferred {
			paths = append(paths, option)
		}
	}
	var last error
	for _, path := range paths {
		if err := ctx.Err(); err != nil {
			return err
		}
		err := attempt(path)
		var assigned *relayRouteError
		if err == nil || errors.As(err, &assigned) {
			p.Lock()
			changed := p.path != path
			if changed || time.Now().After(p.until) {
				p.path, p.until = path, time.Now().Add(5*time.Minute)
			}
			p.Unlock()
			if changed {
				log.Printf("[tunnel] relay transport %s via %s", path.mode, path.address)
			}
			return err
		}
		if !retryRelayTransport(err) {
			return err
		}
		last = fmt.Errorf("%s via %s: %w", path.mode, path.address, err)
	}
	return last
}

func retryRelayTransport(err error) bool {
	var cert *tls.CertificateVerificationError
	var authority x509.UnknownAuthorityError
	var hostname x509.HostnameError
	var invalid x509.CertificateInvalidError
	if errors.As(err, &cert) || errors.As(err, &authority) || errors.As(err, &hostname) || errors.As(err, &invalid) {
		return false
	}
	var opening *relayDialError
	if errors.As(err, &opening) {
		return true
	}
	var netErr net.Error
	return (errors.As(err, &netErr) && netErr.Timeout()) || errors.Is(err, io.EOF) ||
		errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, syscall.ECONNRESET) ||
		errors.Is(err, syscall.ECONNREFUSED) || errors.Is(err, syscall.EHOSTUNREACH) ||
		errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EPIPE)
}

type relayDialError struct{ cause error }

func (e *relayDialError) Error() string { return e.cause.Error() }
func (e *relayDialError) Unwrap() error { return e.cause }

// Both the HTTP client and the WebSocket dialer call this before sending any credentials.
func (p relayPath) dialTLS(ctx context.Context, _, addr string) (net.Conn, error) {
	if addr != relayName+":443" {
		return nil, fmt.Errorf("unexpected relay authority %q", addr)
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	config := &tls.Config{ServerName: relayName, MinVersion: tls.VersionTLS12}
	switch p.mode {
	case "short-tls13", "quic":
		config.MinVersion, config.MaxVersion = tls.VersionTLS13, tls.VersionTLS13
		config.CurvePreferences = []tls.CurveID{tls.X25519, tls.CurveP256}
	case "tls12":
		config.MaxVersion = tls.VersionTLS12
	}
	var conn net.Conn
	var err error
	if p.mode == "quic" {
		conn, err = relayquic.Dial(ctx, p.address, config)
	} else {
		conn, err = (&net.Dialer{}).DialContext(ctx, "tcp4", p.address)
	}
	if err != nil {
		return nil, &relayDialError{err}
	}
	if tcp, ok := conn.(*net.TCPConn); ok {
		_ = tcp.SetNoDelay(true)
	}
	secure := tls.Client(conn, config)
	if err = secure.HandshakeContext(ctx); err != nil {
		conn.Close()
		return nil, &relayDialError{err}
	}
	return secure, nil
}
