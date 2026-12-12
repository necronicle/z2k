package media

import (
	"net/http"
	"net/netip"
	"testing"
)

func TestDomainRoot(t *testing.T) {
	target := Target{Kind: "domain", Pool: "rkn_tcp", URL: "https://meduza.io/", IP: netip.MustParseAddr("93.184.216.34")}
	if _, err := target.validate(); err != nil {
		t.Fatal(err)
	}
	for _, host := range []string{"127.0.0.1", "router.lan", "localhost", "x.local", "a..org", "a.com?param", "a.org/path", "a.org:444", "x@host.org", "-x.org"} {
		if ValidDomain(host) {
			t.Error(host)
		}
	}
	for _, ip := range []string{"::1", "::ffff:127.0.0.1", "192.168.1.1", "100.64.1.3", "169.254.169.254", "fd00::1", "192.0.2.1"} {
		target.IP = netip.MustParseAddr(ip)
		if _, err := target.validate(); err == nil {
			t.Error(ip)
		}
	}
	r := &http.Response{Header: http.Header{"Content-Type": []string{"text/html; charset=UTF-8"}}}
	if !content("domain", r, []byte("<!DOCTYPE html><html><title>News</title>")) || content("domain", r, []byte("not a page")) {
		t.Fatal("HTML validation")
	}
}
