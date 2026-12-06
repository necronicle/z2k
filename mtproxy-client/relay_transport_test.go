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
