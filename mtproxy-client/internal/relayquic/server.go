package relayquic

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"sync"
	"time"

	"github.com/quic-go/quic-go"
)

// Serve forwards one stream per QUIC connection to the fixed relay
// listener. The inner TLS and install authentication terminate at the existing relay.
func Serve(ctx context.Context, socket *net.UDPConn, cert func(*tls.ClientHelloInfo) (*tls.Certificate, error), backend string) error {
	transport := &quic.Transport{Conn: socket, VerifySourceAddress: func(net.Addr) bool { return true }}
	defer transport.Close()
	listener, err := transport.Listen(&tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{ALPN}, GetCertificate: cert}, &quic.Config{
		HandshakeIdleTimeout: 5 * time.Second, MaxIdleTimeout: time.Minute,
		MaxIncomingStreams: 1, MaxIncomingUniStreams: -1,
	})
	if err != nil {
		return err
	}
	defer listener.Close()
	ctx, cancel := context.WithCancel(ctx)
	var clients sync.WaitGroup
	defer func() { cancel(); clients.Wait() }()
	// Match the existing TCP front end's connection limit per source address.
	var mu sync.Mutex
	peers := make(map[netip.Addr]int)
	for {
		conn, err := listener.Accept(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			return err
		}
		peer := conn.RemoteAddr().(*net.UDPAddr).AddrPort().Addr().Unmap()
		mu.Lock()
		if peers[peer] >= 1000 {
			mu.Unlock()
			conn.CloseWithError(1, "connection limit")
			continue
		}
		peers[peer]++
		mu.Unlock()
		clients.Add(1)
		go func() {
			defer clients.Done()
			defer func() {
				mu.Lock()
				peers[peer]--
				if peers[peer] == 0 {
					delete(peers, peer)
				}
				mu.Unlock()
			}()
			stop := context.AfterFunc(ctx, func() { conn.CloseWithError(0, "shutdown") })
			defer stop()
			if err := bridge(conn, backend); err != nil && !errors.Is(err, context.Canceled) {
				log.Printf("QUIC relay: %v", err)
			}
		}()
	}
}

func bridge(conn *quic.Conn, backend string) error {
	defer conn.CloseWithError(0, "")
	openCtx, cancel := context.WithTimeout(conn.Context(), 8*time.Second)
	defer cancel()
	stream, err := conn.AcceptStream(openCtx)
	if err != nil {
		return nil
	}
	target, err := (&net.Dialer{Timeout: 3 * time.Second}).DialContext(openCtx, "tcp4", backend)
	if err != nil {
		return err
	}
	defer target.Close()
	tcp := target.(*net.TCPConn)
	client := conn.RemoteAddr().(*net.UDPAddr)
	local := conn.LocalAddr().(*net.UDPAddr)
	if _, err = fmt.Fprintf(tcp, "PROXY TCP4 %s %s %d %d\r\n", client.IP, local.IP, client.Port, local.Port); err != nil {
		return err
	}

	// Either side may half-close. Let in-flight replies drain, but always
	// unblock the other copy when the peer disappears.
	stop := context.AfterFunc(conn.Context(), func() { tcp.Close() })
	defer stop()
	done := make(chan struct{})
	go func() {
		_, err := io.Copy(tcp, stream)
		if err != nil {
			tcp.Close()
		} else {
			tcp.CloseWrite()
		}
		close(done)
	}()
	_, err = io.Copy(stream, tcp)
	if err == nil {
		stream.Close()
	} else {
		stream.CancelWrite(1)
	}
	// A graceful stream FIN must reach the client before closing the session.
	select {
	case <-conn.Context().Done():
	case <-time.After(3 * time.Second):
	}
	stream.CancelRead(0)
	tcp.Close()
	<-done
	return nil
}
