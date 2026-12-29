package gvsub

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http/httptest"
	"testing"
	"time"
)

func TestProbeRejectsInvalidCertificateButCountsResponse(t *testing.T) {
	srv := httptest.NewTLSServer(nil)
	defer srv.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", srv.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	err = probeHandshake(ctx, conn)
	var verification *tls.CertificateVerificationError
	if !errors.As(err, &verification) {
		t.Fatalf("expected certificate verification failure for %s, got %v", ProbeSNI, err)
	}
	if got := probeVerdict(err); got != Good {
		t.Fatalf("server responded with a certificate, got %v", got)
	}
}

func TestProbeVerdict(t *testing.T) {
	for _, tc := range []struct {
		err  error
		want Verdict
	}{
		{nil, Good},
		{tls.AlertError(40), Good},
		{tls.RecordHeaderError{}, Good},
		{context.DeadlineExceeded, Bad},
		{net.ErrClosed, Bad},
	} {
		if got := probeVerdict(tc.err); got != tc.want {
			t.Errorf("probeVerdict(%v) = %v, want %v", tc.err, got, tc.want)
		}
	}
}
