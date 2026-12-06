// A UDP-only front end for the existing authenticated relay.
package main

import (
	"context"
	"crypto/tls"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/signal"
	"sync"
	"syscall"

	"github.com/necronicle/z2k/mtproxy-client/internal/relayquic"
)

func main() {
	listen := flag.String("listen", "", "local IPv4:UDP port")
	backend := flag.String("backend", "127.0.0.1:8445", "existing loopback PROXY+TLS listener")
	certPath := flag.String("cert", "/var/lib/z2k-relay/acme/85.192.60.175.nip.io", "autocert combined PEM cache entry")
	flag.Parse()
	target, err := net.ResolveTCPAddr("tcp4", *backend)
	if err != nil || !target.IP.IsLoopback() {
		log.Fatal("backend must be a loopback address")
	}
	addr, err := net.ResolveUDPAddr("udp4", *listen)
	if err != nil || addr.IP.To4() == nil || addr.IP.IsUnspecified() || addr.Port == 0 {
		log.Fatal("listen requires an explicit IPv4 and port")
	}
	var mu sync.Mutex
	var last os.FileInfo
	var pair *tls.Certificate
	getCert := func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
		mu.Lock()
		defer mu.Unlock()
		info, err := os.Stat(*certPath)
		if err != nil {
			return nil, err
		}
		if last != nil && os.SameFile(last, info) && last.ModTime().Equal(info.ModTime()) {
			return pair, nil
		}
		pem, err := os.ReadFile(*certPath)
		if err != nil {
			return nil, err
		}
		next, err := tls.X509KeyPair(pem, pem)
		if err != nil {
			return nil, fmt.Errorf("load relay certificate: %w", err)
		}
		pair, last = &next, info
		return pair, nil
	}
	if _, err = getCert(nil); err != nil {
		log.Fatal(err)
	}
	socket, err := net.ListenUDP("udp4", addr)
	if err != nil {
		log.Fatal(err)
	}
	defer socket.Close()
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	log.Printf("QUIC listening on %s, forwarding to %s", addr, target)
	if err = relayquic.Serve(ctx, socket, getCert, target.String()); err != nil {
		log.Fatal(err)
	}
}
