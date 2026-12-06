package relayquic

import (
	"context"
	"crypto/tls"
	"net"
	"time"

	"github.com/quic-go/quic-go"
)

// A connection carries one existing TLS relay session, including registration or WS.
const ALPN = "z2k-relay-stream/1"

type streamConn struct {
	*quic.Stream
	session *quic.Conn
}

func (c *streamConn) LocalAddr() net.Addr  { return c.session.LocalAddr() }
func (c *streamConn) RemoteAddr() net.Addr { return c.session.RemoteAddr() }
func (c *streamConn) Close() error {
	return c.session.CloseWithError(0, "")
}

func Dial(ctx context.Context, address string, config *tls.Config) (net.Conn, error) {
	outer := config.Clone()
	outer.NextProtos = []string{ALPN}
	session, err := quic.DialAddr(ctx, address, outer, &quic.Config{
		HandshakeIdleTimeout:  5 * time.Second,
		KeepAlivePeriod:       20 * time.Second,
		MaxIdleTimeout:        time.Minute,
		MaxIncomingStreams:    -1,
		MaxIncomingUniStreams: -1,
	})
	if err != nil {
		return nil, err
	}
	stream, err := session.OpenStreamSync(ctx)
	if err != nil {
		session.CloseWithError(0, "")
		return nil, err
	}
	return &streamConn{Stream: stream, session: session}, nil
}
