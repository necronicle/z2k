package main

import (
	"bufio"
	"context"
	"flag"
	"net"
	"os"
	"os/exec"
	"strconv"
	"time"
)

// Installed by the router's service manager. A standalone bridge never
// changes DNS or needs a router environment.
var routeHook = flag.String("route-hook", "", "router script to apply verified route changes")

type routeHealth struct{ successes, failures int }
type routeSample struct {
	action, path string
	live, total  int
}

// One vote per completed round, not per IP, retry or client. Real traffic
// can disprove a total outage, but cannot restore DNS. After fallback the
// evidence needed to restore the bridge must come from its own probes.
func (h *routeHealth) observe(good, total int, direct, served bool) routeSample {
	s := routeSample{"hold", "down", good, total}
	switch {
	case good > 0 || direct:
		s.path = "proxy"
		if good == 0 {
			s.path = "direct"
		}
		h.failures = 0
		h.successes = min(3, h.successes+1)
		if h.successes == 3 {
			s.action = "bridge"
		}
	case served:
		s.path = "traffic"
		*h = routeHealth{}
	default:
		h.successes = 0
		h.failures = min(3, h.failures+1)
		if h.failures == 3 {
			s.action = "fallback"
		}
	}
	return s
}

// Repeat the decision on subsequent rounds. The service checks our PID,
// serializes with stop/reload and only writes DNS on an actual transition.
func (s routeSample) publish(hook string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/sh", hook, "route", strconv.Itoa(os.Getpid()), s.action, s.path, strconv.Itoa(s.live), strconv.Itoa(s.total))
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

// Check the same page, through the same resolver and socket mark as a
// DIRECT client. Never resolve through the override we're deciding about.
// Share a single probe deadline across DNS and all candidate addresses.
func probeDirect(dial func(context.Context, string, string) (net.Conn, error)) bool {
	host, port, err := net.SplitHostPort(*healthHost)
	if !*directFallback || err != nil || port != "443" || !directHostAllowed(host) {
		return false
	}
	deadline := time.Now().Add(*probeTO)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	dns, done := context.WithTimeout(ctx, *resolveTO)
	ips, err := directLookup(dns, host)
	done()
	if err != nil {
		return false
	}
	var candidates []string
	for _, addr := range ips {
		if ip := net.ParseIP(addr); ip != nil && routableUnicast(ip) {
			candidates = append(candidates, addr)
		}
	}
	for i, addr := range candidates {
		if ctx.Err() != nil {
			break
		}
		// Leave time for IPv4 if the router has unusable IPv6 (or vice versa).
		until := deadline
		if left := len(candidates) - i; left > 1 {
			until = time.Now().Add(time.Until(deadline) / time.Duration(left))
		}
		attempt, stop := context.WithDeadline(ctx, until)
		c, err := dial(attempt, "tcp", net.JoinHostPort(addr, port))
		stop()
		if err != nil {
			continue
		}
		c.SetDeadline(until)
		full, _ := probePage(c, bufio.NewReader(c), host, "direct:"+addr)
		c.Close()
		if full {
			return true
		}
	}
	return false
}
