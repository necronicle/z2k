package domainroute

import (
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestKernelAuditBatchesChecksByFamily(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "inspect")
	if err := os.WriteFile(path, []byte(`#!/bin/sh
echo "$*" >> "$LOG"
case "$*" in
  "list -terse") printf '%s' "$COUNTS" ;;
  "-w -t mangle -S PREROUTING") printf '%s' "$MARKS" ;;
  *) exit 1 ;;
esac
`), 0700); err != nil {
		t.Fatal(err)
	}
	log := filepath.Join(dir, "calls")
	t.Setenv("LOG", log)
	pairSet := PairSet{Binary: path, IPTablesBinary: path, IP6TablesBinary: path, MACOf: func(netip.Addr) (string, bool) { return "aa:bb:cc:dd:ee:ff", true }}
	client := netip.MustParseAddr("192.168.1.10")
	sizes := map[markKey]int{{client, false}: 2, {client, true}: 1, {networkWide, false}: 1}
	const counts = "Name: z2kd_192.168.1.10\nNumber of entries: 2\nName: z2kd6_192.168.1.10\nNumber of entries: 1\nName: z2k_warp_xdns\nNumber of entries: 1\n"
	const v4 = "-A PREROUTING -s 192.168.1.10/32 -m set --match-set z2kd_192.168.1.10 dst -j Z2K_WARP\n"
	const v6 = "-A PREROUTING -m mac --mac-source AA:BB:CC:DD:EE:FF -m set --match-set z2kd6_192.168.1.10 dst -j Z2K_WARP\n"
	t.Setenv("COUNTS", counts)
	t.Setenv("MARKS", v4+v6)
	if r := pairSet.audit(sizes); r.pairs || r.excl || len(r.missing) != 0 {
		t.Fatalf("healthy sets: %+v", r)
	}
	calls, err := os.ReadFile(log)
	if err != nil || strings.Count(string(calls), "\n") != 3 {
		t.Fatalf("expected three calls: %s %v", calls, err)
	}
	t.Setenv("MARKS", v4)
	if r := pairSet.audit(sizes); !r.pairs || r.excl || len(r.missing) != 1 || r.missing[0] != (markKey{client, true}) {
		t.Fatalf("missing v6 mark: %+v", r)
	}
	t.Setenv("MARKS", v4+v6)
	t.Setenv("COUNTS", strings.Replace(counts, "entries: 2", "entries: 0", 1))
	if r := pairSet.audit(sizes); !r.pairs || r.excl {
		t.Fatalf("flushed set: %+v", r)
	}
	t.Setenv("COUNTS", strings.Split(counts, "Name: z2k_warp_xdns")[0])
	if r := pairSet.audit(sizes); r.pairs || !r.excl {
		t.Fatalf("missing exclusions: %+v", r)
	}
}
