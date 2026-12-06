package relayquic

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestQUICForwardsStreamAndObservedPeer(t *testing.T) {
	keys := httptest.NewTLSServer(http.NotFoundHandler())
	defer keys.Close()
	cert := keys.TLS.Certificates[0]
	roots := x509.NewCertPool()
	roots.AddCert(keys.Certificate())
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	target, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	data := make([]byte, 128*1024)
	if _, err = rand.Read(data); err != nil {
		t.Fatal(err)
	}
	header := make(chan string, 1)
	go func() {
		c, err := target.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(8 * time.Second))
		r := bufio.NewReader(c)
		line, _ := r.ReadString('\n')
		header <- line
		io.CopyN(c, r, int64(len(data)))
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		done <- Serve(ctx, socket, func(*tls.ClientHelloInfo) (*tls.Certificate, error) { return &cert, nil }, target.Addr().String())
	}()
	cfg := &tls.Config{ServerName: "example.com", RootCAs: roots}
	conn, err := Dial(ctx, socket.LocalAddr().String(), cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(6 * time.Second))
	if _, err = conn.Write(data); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(data))
	if _, err = io.ReadFull(conn, got); err != nil || !bytes.Equal(data, got) {
		t.Fatalf("bad echo: %v", err)
	}
	fields := strings.Fields(<-header)
	_, port, _ := net.SplitHostPort(conn.LocalAddr().String())
	if len(fields) != 6 || fields[0] != "PROXY" || fields[1] != "TCP4" || fields[2] != "127.0.0.1" || fields[4] != port {
		t.Fatalf("incorrect source: %v", fields)
	}
	conn.Close()
	cancel()
	if err = <-done; err != nil {
		t.Fatal(err)
	}
}
