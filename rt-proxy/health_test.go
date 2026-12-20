package main

import (
	"bufio"
	"strings"
	"testing"
	"time"
)

func TestEarlyPublicationSurvivesDemotion(t *testing.T) {
	p := &pool{all: []string{"slow", "fast"}}
	release := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		p.probeAll(func(ip string) health {
			if ip == "slow" {
				<-release
				return dead
			}
			return healthy
		})
	}()
	until := time.Now().Add(time.Second)
	for p.liveCount() == 0 && time.Now().Before(until) {
		time.Sleep(time.Millisecond)
	}
	got := p.pick()
	p.demote("fast")
	close(release)
	<-done
	if got != "fast" || p.liveCount() != 0 {
		t.Fatalf("early pick=%q final=%v", got, p.live)
	}
}

func TestHealthPriorityAndRecovery(t *testing.T) {
	p := &pool{all: []string{"a", "b"}, live: []string{"old"}}
	for _, tc := range []struct {
		a, b health
		want string
	}{
		{indexOnly, healthy, "b"}, {indexOnly, dead, "a"}, {dead, dead, ""}, {healthy, indexOnly, "a"},
	} {
		p.probeAll(func(ip string) health {
			if ip == "a" {
				return tc.a
			}
			return tc.b
		})
		if got := p.pick(); got != tc.want || p.liveCount() > 1 {
			t.Fatalf("%+v: %v", tc, p.live)
		}
	}
}

func TestProbePage(t *testing.T) {
	topic := "<link rel=\"canonical\" href=\"https://rutracker.org/forum/viewtopic.php?t=5567613\"><title>Topic :: RuTracker.org</title>"
	for _, tc := range []struct {
		name, status, body string
		want               health
	}{
		{"topic", "200 OK", topic + strings.Repeat("x", 8192), healthy},
		{"partial", "200 OK", topic + strings.Repeat("x", 1200), dead},
		{"challenge", "403 Forbidden", strings.Repeat("x", 10000), dead},
		{"fake success", "200 OK", "<title>Just a moment...</title>" + strings.Repeat("x", 10000), dead},
		{"missing", "404 Not Found", "", missingTopic},
		{"redirect", "302 Found", "", missingTopic},
		{"empty", "200 OK", "", dead},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rd := bufio.NewReader(strings.NewReader("HTTP/1.1 " + tc.status + "\r\nContent-Type: text/html\r\n\r\n" + tc.body))
			if got := readProbePage(rd, topicPath); got != tc.want {
				t.Fatalf("got %v want %v", got, tc.want)
			}
		})
	}
}

func TestDirectCandidateOrder(t *testing.T) {
	const v6 = "2606:4700::1111"
	const v4 = "104.21.32.39"
	for _, tc := range []struct {
		input, want string
		dual        bool
	}{
		{v4 + " 172.67.182.196 " + v6, v6 + " " + v4 + " 172.67.182.196", true},
		{v6 + " 2606:4700::2222 " + v4, v6 + " " + v4 + " 2606:4700::2222", true},
		{"::1 10.171.171.171 garbage fe80::1 " + v4, v4, false},
		{v6, v6, false},
		{"127.0.0.1 ::ffff:192.168.0.1", "", false},
	} {
		got, dual := directCandidates(strings.Fields(tc.input))
		if strings.Join(got, " ") != tc.want || dual != tc.dual {
			t.Errorf("%q: candidates=%v dual=%v", tc.input, got, dual)
		}
	}
}

func TestProbeNodeFallback(t *testing.T) {
	for _, tc := range []struct {
		status string
		want   health
	}{
		{"200 OK", healthy},
		{"404 Not Found", indexOnly},
		{"403 Forbidden", dead},
		{"520 Server Error", dead},
	} {
		t.Run(tc.status, func(t *testing.T) {
			withProbeAgainst(t, startFakeMasqueProxy(t, *probeBytes+2048, tc.status))
			if got := probeNode("127.0.0.1"); got != tc.want {
				t.Fatalf("got %v want %v", got, tc.want)
			}
		})
	}
}
