package main

import (
	"context"
	"crypto/x509"
	"errors"
	"slices"
	"testing"
	"time"
)

func TestRelayPathOrderCacheAndRefusal(t *testing.T) {
	p := new(relayPreference)
	var tried []relayPath
	want := relayPath{reserveRelay, "quic"}
	if err := p.try(context.Background(), func(route relayPath) error {
		tried = append(tried, route)
		if route == want {
			return nil
		}
		return context.DeadlineExceeded
	}); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(tried, relayPaths) || tried[0].address != primaryRelay {
		t.Fatal(tried)
	}
	for _, failure := range []error{errAuthRefused, errIdentityTaken, &relayDialError{x509.UnknownAuthorityError{}}} {
		tried = nil
		err := p.try(context.Background(), func(route relayPath) error { tried = append(tried, route); return failure })
		if !errors.Is(err, failure) || !slices.Equal(tried, []relayPath{want}) {
			t.Fatal(err, tried)
		}
	}
	p.until = time.Now().Add(-time.Minute)
	var next relayPath
	p.try(context.Background(), func(route relayPath) error { next = route; return nil })
	if next != relayPaths[0] {
		t.Fatal(next)
	}
}

func TestRelayAuthenticatedReadTimeout(t *testing.T) {
	for _, pair := range [][2]string{{primaryRelay, reserveRelay}, {reserveRelay, primaryRelay}} {
		t.Run(pair[0], func(t *testing.T) {
			fr := newFakeRelay(t)
			tc := newTestClient(t, fr)
			ws, err := tc.connectTunnelWS()
			if err != nil {
				t.Fatal(err)
			}
			tc.generalPath = relayPath{pair[0], "default"}
			tc.generalIdentity = tc.identity.Load()
			officialRelay.path = tc.generalPath
			officialRelay.until = time.Now().Add(time.Minute)
			defer func() { officialRelay = relayPreference{} }()
			if err := ws.SetReadDeadline(time.Now().Add(25 * time.Millisecond)); err != nil {
				t.Fatal(err)
			}
			tc.serveSession(ws)
			var tried []relayPath
			err = officialRelay.try(tc.ctx, func(path relayPath) error {
				tried = append(tried, path)
				return nil
			})
			if err != nil || len(tried) != 1 || tried[0].address != pair[1] {
				t.Fatalf("after stall on %s tried %v: %v", pair[0], tried, err)
			}
		})
	}
}

func TestRelayTimeoutKeepsFallbackAndHonorsRefusal(t *testing.T) {
	primary := relayPath{primaryRelay, "default"}
	for _, failure := range []error{context.DeadlineExceeded, errAuthRefused} {
		p := relayPreference{path: primary, until: time.Now().Add(time.Minute)}
		p.readTimeout(primary)
		var tried []string
		err := p.try(context.Background(), func(path relayPath) error {
			tried = append(tried, path.address)
			if path.address == reserveRelay {
				return failure
			}
			return nil
		})
		if failure == errAuthRefused {
			if !errors.Is(err, errAuthRefused) || !slices.Equal(tried, []string{reserveRelay}) {
				t.Fatalf("refusal: %v %v", tried, err)
			}
		} else if err != nil || !slices.Equal(tried, []string{reserveRelay, primaryRelay}) {
			t.Fatalf("unreachable reserve: %v %v", tried, err)
		}
	}
}
