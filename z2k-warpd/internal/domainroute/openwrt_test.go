//go:build linux && openwrtlab

package domainroute

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

// Run only in the disposable, network-isolated router from tests/openwrt/domainroute.sh.
func TestOpenWrtDNSQueue(t *testing.T) {
	if os.Getenv("Z2K_OPENWRT_DNS_LAB") != "1" {
		t.Fatal("use tests/openwrt/domainroute.sh")
	}
	run := func(bin string, args ...string) {
		t.Helper()
		if out, err := exec.Command(bin, args...).CombinedOutput(); err != nil {
			t.Fatalf("%s %v: %v %s", bin, args, err, out)
		}
	}
	const client = "192.168.77.8"
	const set = "z2kd_" + client
	run("ip", "link", "set", "lo", "up")
	run("ip", "addr", "add", client+"/32", "dev", "lo")
	run("iptables", "-t", "mangle", "-N", "Z2K_WARP")
	run("iptables", "-I", "OUTPUT", "-o", "lo", "-p", "udp", "--sport", "53", "-j", "NFQUEUE", "--queue-num", "189")
	dir := t.TempDir()
	opts := Options{DomainPath: filepath.Join(dir, "domains"), SnapshotPath: filepath.Join(dir, "pairs"), StatusPath: filepath.Join(dir, "status"), ExcludePath: filepath.Join(dir, "exclude"), ExcludeSnapshotPath: filepath.Join(dir, "excluded-pairs")}
	for _, p := range []string{opts.DomainPath, opts.ExcludePath} {
		if err := os.WriteFile(p, []byte("v1\nselected.example\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	observer := NewObserver(Rules{})
	done := make(chan error, 1)
	go func() { done <- observer.Run(ctx, opts) }()
	waitFor := func(condition func() bool) {
		t.Helper()
		deadline := time.Now().Add(9 * time.Second)
		for !condition() {
			select {
			case err := <-done:
				t.Fatalf("observer stopped: %v", err)
			default:
			}
			if time.Now().After(deadline) {
				t.Fatalf("timeout: %+v", observer.status())
			}
			time.Sleep(50 * time.Millisecond)
		}
	}
	waitFor(func() bool { _, err := os.Stat(opts.StatusPath); return err == nil })
	send, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 53})
	if err != nil {
		t.Fatal(err)
	}
	defer send.Close()
	recv, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.ParseIP(client)})
	if err != nil {
		t.Fatal(err)
	}
	defer recv.Close()
	wire := reply(t, []dnsmessage.Resource{aRecord("selected.example", [4]byte{8, 8, 8, 8}, 180)}, nil)
	for i := 0; i < 100; i++ {
		if _, err := send.WriteTo(wire, recv.LocalAddr()); err != nil {
			t.Fatal(err)
		}
		recv.SetReadDeadline(time.Now().Add(2 * time.Second))
		var buf [4096]byte
		if _, _, err := recv.ReadFrom(buf[:]); err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			// Первый ответ отпущен только после установки обеих записей.
			for _, name := range []string{set, ExclSetName} {
				run("ipset", "test", name, "8.8.8.8")
			}
		}
	}
	stats := observer.status().DNSCapture
	t.Logf("capture: %+v", stats)
	if stats.RouteReadySamples != 100 || stats.QueueOverflows != 0 || stats.HoldTimeouts != 0 {
		t.Fail()
	}
	run("ipset", "flush", set)
	run("ipset", "flush", ExclSetName)
	run("iptables", "-t", "mangle", "-F", "PREROUTING")
	waitFor(func() bool {
		return exec.Command("ipset", "test", set, "8.8.8.8").Run() == nil &&
			exec.Command("ipset", "test", ExclSetName, "8.8.8.8").Run() == nil &&
			exec.Command("iptables", "-t", "mangle", "-C", "PREROUTING", "-s", client+"/32", "-m", "set", "--match-set", set, "dst", "-j", "Z2K_WARP").Run() == nil
	})
	// Переполненные наборы требуют проверки самих адресов. Чужой набор
	// с похожим префиксом не принадлежит наблюдателю.
	run("ipset", "create", "z2kd_other", "hash:ip")
	for _, name := range []string{set, ExclSetName, "z2kd_other"} {
		run("ipset", "add", name, "9.9.9.9")
	}
	waitFor(func() bool {
		return exec.Command("ipset", "test", set, "9.9.9.9").Run() != nil &&
			exec.Command("ipset", "test", ExclSetName, "9.9.9.9").Run() != nil
	})
	run("ipset", "test", "z2kd_other", "9.9.9.9")
	for _, name := range []string{set, ExclSetName} {
		run("ipset", "test", name, "8.8.8.8")
	}
	for _, p := range []string{opts.DomainPath, opts.ExcludePath} {
		if err := os.WriteFile(p, []byte("v1\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	waitFor(func() bool {
		return observer.status().Rules == 0 &&
			exec.Command("ipset", "list", set).Run() != nil &&
			exec.Command("ipset", "test", ExclSetName, "8.8.8.8").Run() != nil
	})
	cancel()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	var final Status
	data, err := os.ReadFile(opts.StatusPath)
	if err != nil || json.Unmarshal(data, &final) != nil || final.Active || final.Pairs != 0 || final.ExclPairs != 0 || final.DNSCapture != stats {
		t.Fatalf("on-disk status: %s %v", data, err)
	}
}
