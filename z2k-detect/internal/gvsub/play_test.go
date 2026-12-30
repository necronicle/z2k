package gvsub

import (
	"net/netip"
	"os"
	"strings"
	"testing"
)

func TestPlayDNSAndPreflight(t *testing.T) {
	for _, host := range []string{"rr4---sn-example-a.gvt1.com", "r4.sn-example-b.gvt1.com", "RR4---SN-EXAMPLE-A.GVT1.COM."} {
		for _, ip := range []string{"74.125.99.1", "2a00:1450:4001:44::4"} {
			t.Run(host+ip, func(t *testing.T) {
				a := netip.MustParseAddr(ip)
				typ := uint16(1)
				if a.Is6() {
					typ = 28
				}
				ans, ok := ParseReply(ipv4udp(dnsReply(strings.TrimSuffix(host, "."), rr{typ, a.AsSlice()})))
				if !ok {
					t.Fatal("gvt1 DNS ignored")
				}
				s, _, _, _ := newSvc()
				s.IPFile = t.TempDir() + "/ips"
				s.OnDNS(ans.Name, ans.Addrs)
				b, err := os.ReadFile(s.IPFile)
				if err != nil || !strings.Contains(string(b), ip+"\n") {
					t.Fatalf("not published before DNS release: %q %v", b, err)
				}
			})
		}
	}
	for _, host := range []string{"gvt1.com", "evilgvt1.com", "not-cache.gvt1.com", "rr4---sn-test.gvt1.com.evil"} {
		if IsTarget(host) {
			t.Errorf("unexpected target %s", host)
		}
	}
}

func TestProviderNeverInPreflight(t *testing.T) {
	for _, host := range []string{"rr2---sn-example-node.googlevideo.com", "r2.sn-example-node.gvt1.com"} {
		t.Run(host, func(t *testing.T) {
			s, _, _, _ := newSvc()
			dir := t.TempDir()
			s.IPFile, s.StatusPath = dir+"/ips", dir+"/status"
			ips := []netip.Addr{netip.MustParseAddr("192.0.2.141"), netip.MustParseAddr("2001:db8::d")}
			check := func() {
				t.Helper()
				b, err := os.ReadFile(s.IPFile)
				if err != nil || string(b) != ipFileSentinels {
					t.Fatalf("GGC addresses: %q %v", b, err)
				}
			}
			s.OnDNS(host, ips)
			check()
			s.OnDNS("r2.sn-example-node.c.youtube.com", ips)
			check()
			s.writeStatus()
			if err := os.WriteFile(s.IPFile, []byte(ipFileSentinels+"192.0.2.141\n2001:db8::d\n"), 0600); err != nil {
				t.Fatal(err)
			}
			restored, _, _, _ := newSvc()
			restored.IPFile, restored.StatusPath = s.IPFile, s.StatusPath
			restored.Restore()
			restored.writeIPs()
			check()
			if err := os.Remove(s.StatusPath); err != nil {
				t.Fatal(err)
			}
			bare, _, _, _ := newSvc()
			bare.IPFile = s.IPFile
			bare.Restore()
			bare.writeIPs()
			if b, err := os.ReadFile(s.IPFile); err != nil || string(b) != ipFileSentinels {
				t.Fatalf("unverified addresses restored: %q %v", b, err)
			}
		})
	}
}

func TestPlayWantedIgnoresRetiredKey(t *testing.T) {
	p := t.TempDir() + "/config"
	for _, old := range []string{"0", "1", ""} {
		for _, reply := range []string{"0", "1"} {
			for _, provider := range []string{"0", "1"} {
				body := "Z2K_YOUTUBE_VIDEO_ENABLED=" + reply + "\nZ2K_YOUTUBE_VIDEO_METHOD=preflight\nZ2K_PROVIDER_CACHE=" + provider + "\n"
				if old != "" {
					body += "Z2K_GV_SUBST=" + old + "\n"
				}
				if err := os.WriteFile(p, []byte(body), 0600); err != nil {
					t.Fatal(err)
				}
				if got := wanted(Config{ConfigPath: p}); got != (reply == "1") {
					t.Errorf("%s wanted=%t", body, got)
				}
			}
		}
	}
}

func TestServerReplyProbesDNSAddress(t *testing.T) {
	s, n, _, _ := newSvc()
	wait(t, s.OnDNS(gvName, []netip.Addr{bad}))
	n.mu.Lock()
	calls := n.calls
	n.mu.Unlock()
	if calls != 1 {
		t.Fatalf("DNS address probes=%d, want 1", calls)
	}
}

func TestProviderObservationPublishedBeforeDNSRelease(t *testing.T) {
	s, _, _, _ := newSvc()
	s.StatusPath = t.TempDir() + "/status"
	s.IPFile = t.TempDir() + "/ips"
	s.OnDNS("rr2---sn-cache.gvt1.com", []netip.Addr{netip.MustParseAddr("192.0.2.141")})
	b, e := os.ReadFile(s.StatusPath + ".neutral")
	if e != nil || !strings.Contains(string(b), "provider c000028d") {
		t.Fatalf("provider observation not synchronous: %q %v", b, e)
	}
}

func TestTeardownRemovesLegacyDNSRules(t *testing.T) {
	var calls []string
	r := IPTables{Run: func(bin string, args ...string) error {
		calls = append(calls, bin+" "+strings.Join(args, " "))
		return os.ErrNotExist
	}}
	r.Teardown()
	for _, bin := range []string{"iptables", "ip6tables"} {
		for _, kind := range []string{"video", "cache", "gvt1"} {
			rule := strings.Join(r.dnsRule(kind), " ")
			old := strings.ReplaceAll(rule, "--icase ", "")
			if !strings.Contains(strings.Join(calls, "\n"), bin+" -w -t mangle -D OUTPUT "+old) {
				t.Fatalf("legacy %s/%s DNS rule not removed", bin, kind)
			}
		}
	}
}
func TestGGCExcludesOtherAddresses(t *testing.T) {
	s, _, _, _ := newSvc()
	s.IPFile = t.TempDir() + "/ips"
	for _, host := range []string{"r1.sn-test.c.youtube.com", "redirector.googlevideo.com", "rr2---sn-x.googlevideo.com.example.org", "example.org"} {
		<-s.OnDNS(host, []netip.Addr{netip.MustParseAddr("192.0.2.141"), netip.MustParseAddr("2001:db8::d")})
	}
	<-s.OnDNS(gvName, []netip.Addr{netip.MustParseAddr("192.168.1.1"), netip.MustParseAddr("fd00::1")})
	if b, err := os.ReadFile(s.IPFile); err != nil || string(b) != ipFileSentinels {
		t.Fatalf("unexpected addresses: %q %v", b, err)
	}
}
func TestGGCOnlyAddressesForQuestion(t *testing.T) {
	msg := dnsReply(gvName, rr{1, []byte{192, 0, 2, 141}}, rr{1, []byte{192, 0, 2, 222}})
	pos := len(msg) - 16
	msg = append(msg[:pos], append(name("unrelated.example"), msg[pos+2:]...)...)
	ans, ok := parseDNS(msg)
	if !ok || len(ans.Addrs) != 1 || ans.Addrs[0].String() != "192.0.2.141" {
		t.Fatalf("unexpected addresses %v", ans.Addrs)
	}
}

func TestObserverOnlyForActivePreflight(t *testing.T) {
	path := t.TempDir() + "/config"
	for _, tc := range []struct {
		mode string
		yt   string
		want bool
	}{
		{"preflight", "1", true},
		{"preflight", "0", false},
		{"ws", "1", false},
		{"ws-disorder", "1", false},
		{"ws-disorder2", "1", false},
		{"ws-fake", "1", false},
	} {
		body := "Z2K_YOUTUBE_VIDEO_ENABLED=1\nZ2K_YOUTUBE_VIDEO_METHOD=" + tc.mode + "\nZ2K_CATEGORY_YOUTUBE=" + tc.yt + "\n"
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
		if got := wanted(Config{ConfigPath: path}); got != tc.want {
			t.Errorf("mode=%s, youtube=%s: wanted=%v, want %v", tc.mode, tc.yt, got, tc.want)
		}
	}
}

func TestObserverIgnoresOldPreferenceAndRequiresOptIn(t *testing.T) {
	path := t.TempDir() + "/config"
	for _, config := range []string{
		"Z2K_CATEGORY_YOUTUBE=1\n",
		"Z2K_GV_SERVER_REPLY2=1\nZ2K_YOUTUBE_VIDEO_MODE=preflight\n",
		"Z2K_YOUTUBE_VIDEO_ENABLED=1\n",
		"Z2K_YOUTUBE_VIDEO_METHOD=preflight\n",
		"Z2K_YOUTUBE_VIDEO_ENABLED=0\nZ2K_YOUTUBE_VIDEO_METHOD=preflight\n",
	} {
		if err := os.WriteFile(path, []byte(config), 0600); err != nil {
			t.Fatal(err)
		}
		if wanted(Config{ConfigPath: path}) {
			t.Errorf("unexpected observer for %q", config)
		}
	}
}
