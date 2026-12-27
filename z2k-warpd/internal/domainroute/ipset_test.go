package domainroute

import (
	"errors"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func pairSetStubs(t *testing.T, stale string) (PairSet, string) {
	t.Helper()
	dir := t.TempDir()
	log := filepath.Join(dir, "commands")
	ipset := filepath.Join(dir, "ipset")
	iptables := filepath.Join(dir, "iptables")
	ipsetScript := `#!/bin/sh
echo "ipset $*" >> "$Z2K_PAIR_LOG"
echo "$*" >> "$Z2K_PAIR_LOG.exec"
failure() {
	if [ "$1 $2" = "$Z2K_PAIR_FAIL" ]; then
		echo "simulated kernel failure" >&2
		exit 2
	fi
}
missing() {
	echo "ipset v7.21: ${1}The set with the given name does not exist" >&2
	exit 1
}
failure "$1" "$2"
case "$1" in
	restore)
		n=0
		while read -r command name args; do
			n=$((n + 1))
			echo "ipset $command $name $args" >> "$Z2K_PAIR_LOG"
			failure "$command" "$name"
			case "$command" in
				create) : > "$Z2K_PAIR_LOG.$name" ;;
				del)
					if [ "$name" = "$Z2K_PAIR_MISSING" ] && [ ! -f "$Z2K_PAIR_LOG.$name" ]; then
						missing "Error in line $n: "
					fi
					;;
			esac
		done
		;;
	list) printf '%s\n' "$Z2K_STALE_SET" ;;
	save)
		if [ "$2" = "$Z2K_PAIR_MISSING" ] && [ ! -f "$Z2K_PAIR_LOG.$2" ]; then
			missing
		fi
		if [ "$2" = "$Z2K_PAIR_RETAINED" ]; then
			printf 'create %s hash:ip\nadd %s 8.8.8.8 timeout 60\n' "$2" "$2"
		fi
		;;
esac
exit 0
`
	iptablesScript := "#!/bin/sh\necho \"iptables $*\" >> \"$Z2K_PAIR_LOG\"\ncase \"$*\" in *' -C '*) exit 1;; esac\n"
	if err := os.WriteFile(ipset, []byte(ipsetScript), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(iptables, []byte(iptablesScript), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("Z2K_PAIR_LOG", log)
	t.Setenv("Z2K_STALE_SET", stale)
	t.Setenv("Z2K_PAIR_FAIL", "")
	t.Setenv("Z2K_PAIR_MISSING", "")
	t.Setenv("Z2K_PAIR_RETAINED", "")
	return PairSet{Binary: ipset, IPTablesBinary: iptables}, log
}

func readPairLog(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestPairSetWritesClientScopedDestinationAndTimeout(t *testing.T) {
	s, log := pairSetStubs(t, "")
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	dest := netip.MustParseAddr("8.8.8.8")
	if err := s.Apply([]Change{{Client: client, Dest: dest, Expiry: now.Add(20 * time.Second)}}, now); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	for _, part := range []string{
		"ipset create z2kd_192.168.1.10 hash:ip family inet timeout 3600 maxelem 8192 -exist",
		"ipset add z2kd_192.168.1.10 8.8.8.8 timeout 20 -exist",
		"iptables -w -t mangle -A PREROUTING -s 192.168.1.10/32 -m set --match-set z2kd_192.168.1.10 dst -j Z2K_WARP",
	} {
		if !strings.Contains(string(b), part) {
			t.Fatalf("missing %q in %s", part, b)
		}
	}
	if err := s.Apply([]Change{{Client: client, Dest: dest, Delete: true}}, now); err != nil {
		t.Fatal(err)
	}
	b, _ = os.ReadFile(log)
	if !strings.Contains(string(b), "ipset del z2kd_192.168.1.10 8.8.8.8 -exist") {
		t.Fatalf("missing deletion: %s", b)
	}
}

func TestPairSetReplacesStaleClientSets(t *testing.T) {
	s, log := pairSetStubs(t, "z2kd_192.168.1.99")
	if err := s.ReplaceAll(nil, time.Unix(100, 0)); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	got := string(b)
	for _, part := range []string{
		"iptables -w -t mangle -D PREROUTING -s 192.168.1.99/32 -m set --match-set z2kd_192.168.1.99 dst -j Z2K_WARP",
		"iptables -w -t mangle -D PREROUTING -s 192.168.1.99/32 -m set --match-set z2kd_192.168.1.99 dst -j MARK --set-xmark 0x989/0x989",
		"ipset destroy z2kd_192.168.1.99",
	} {
		if !strings.Contains(got, part) {
			t.Fatalf("missing %q in %s", part, got)
		}
	}
}

func TestPairSetDeduplicatesCreateAndMarkPerClientInBatch(t *testing.T) {
	s, log := pairSetStubs(t, "")
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	d1 := netip.MustParseAddr("8.8.8.8")
	d2 := netip.MustParseAddr("8.8.4.4")
	if err := s.Apply([]Change{
		{Client: client, Dest: d1, Expiry: now.Add(20 * time.Second)},
		{Client: client, Dest: d2, Expiry: now.Add(30 * time.Second)},
	}, now); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	got := string(b)
	if n := strings.Count(got, "ipset create z2kd_192.168.1.10"); n != 1 {
		t.Fatalf("expected 1 ipset create for batch, got %d:\n%s", n, got)
	}
	if n := strings.Count(got, "iptables -w -t mangle -A PREROUTING -s 192.168.1.10/32"); n != 1 {
		t.Fatalf("expected 1 iptables -A for batch, got %d:\n%s", n, got)
	}
}

// Ответ DNS ждёт записи: адреса пачки — одним запуском ipset, а правило метки
// известного устройства не проверяется на каждом ответе (iptables ~100 мс).
func TestPairSetBatchesAddsAndSkipsKnownMarks(t *testing.T) {
	s, log := pairSetStubs(t, "")
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	marked := make(marks)
	batch := []Change{
		{Client: client, Dest: netip.MustParseAddr("8.8.8.8"), Expiry: now.Add(20 * time.Second)},
		{Client: client, Dest: netip.MustParseAddr("8.8.4.4"), Expiry: now.Add(20 * time.Second)},
	}
	for i := 0; i < 2; i++ {
		if err := s.apply(batch, now, marked); err != nil {
			t.Fatal(err)
		}
	}
	b, _ := os.ReadFile(log)
	got := string(b)
	if n := strings.Count(got, "ipset restore -exist"); n != 2 {
		t.Fatalf("expected one restore per batch, got %d:\n%s", n, got)
	}
	if n := strings.Count(got, "iptables -w -t mangle -C"); n != 1 {
		t.Fatalf("mark checked %d times for a known device:\n%s", n, got)
	}
	// Apply (проход таймера) проверяет правило всегда.
	if err := s.Apply(batch, now); err != nil {
		t.Fatal(err)
	}
	b, _ = os.ReadFile(log)
	if n := strings.Count(string(b), "iptables -w -t mangle -C"); n != 2 {
		t.Fatalf("timer pass must re-check the mark: %d", n)
	}
}

func TestPairSetBatchesDeletesAndChecksEachSetOnce(t *testing.T) {
	s, log := pairSetStubs(t, "")
	client := netip.MustParseAddr("192.168.1.10")
	other := netip.MustParseAddr("192.168.1.11")
	t.Setenv("Z2K_PAIR_RETAINED", pairSetName(other, false))
	marked := marks{{client, false}: true, {other, false}: true}
	var changes []Change
	for i := range 250 {
		dest := netip.AddrFrom4([4]byte{8, 8, 4, byte(i)})
		changes = append(changes, Change{Client: client, Dest: dest, Delete: true},
			Change{Client: other, Dest: dest, Delete: true})
	}
	if err := s.apply(changes, time.Unix(100, 0), marked); err != nil {
		t.Fatal(err)
	}
	want := "restore -exist\nsave z2kd_192.168.1.10\ndestroy z2kd_192.168.1.10\nsave z2kd_192.168.1.11\n"
	if got := readPairLog(t, log+".exec"); got != want {
		t.Fatalf("ipset processes:\n%s\nwant:\n%s", got, want)
	}
	got := readPairLog(t, log)
	if n := strings.Count(got, "ipset del "); n != 500 {
		t.Fatalf("got %d delete operations, want 500", n)
	}
	if marked[markKey{client, false}] || !marked[markKey{other, false}] {
		t.Fatalf("marks after checking both sets: %+v", marked)
	}
}

func TestPairSetPreservesMixedChangeOrder(t *testing.T) {
	const name = "z2kd_192.168.1.10"
	s, log := pairSetStubs(t, name)
	t.Setenv("Z2K_PAIR_RETAINED", name)
	client := netip.MustParseAddr("192.168.1.10")
	dest := netip.MustParseAddr("8.8.8.8")
	now := time.Unix(100, 0)
	if err := s.Apply([]Change{
		{Client: client, Dest: dest, Delete: true},
		{Client: client, Dest: dest, Expiry: now.Add(60 * time.Second)},
		{Client: client, Dest: dest, Delete: true},
		{Client: client, Dest: dest, Expiry: now.Add(30 * time.Second)},
	}, now); err != nil {
		t.Fatal(err)
	}
	got := readPairLog(t, log)
	want := "ipset restore -exist\n" +
		"ipset del " + name + " 8.8.8.8 -exist\n" +
		"ipset create " + name + " hash:ip family inet timeout 3600 maxelem 8192 -exist\n" +
		"ipset add " + name + " 8.8.8.8 timeout 60 -exist\n" +
		"ipset del " + name + " 8.8.8.8 -exist\n" +
		"ipset add " + name + " 8.8.8.8 timeout 30 -exist\n" +
		"ipset save " + name + "\n"
	if !strings.HasPrefix(got, want) || strings.Contains(got, "destroy") {
		t.Fatalf("mixed operations:\n%s\nwant prefix:\n%s", got, want)
	}
}

func TestPairSetRetriesDeletesWhenASetDisappeared(t *testing.T) {
	const liveName = "z2kd_192.168.1.10"
	const goneName = "z2kd_192.168.1.11"
	s, log := pairSetStubs(t, liveName)
	t.Setenv("Z2K_PAIR_MISSING", goneName)
	live := netip.MustParseAddr("192.168.1.10")
	gone := netip.MustParseAddr("192.168.1.11")
	dest := netip.MustParseAddr("8.8.8.8")
	marked := marks{{live, false}: true, {gone, false}: true}
	if err := s.apply([]Change{
		{Client: live, Dest: dest, Delete: true},
		{Client: gone, Dest: dest, Delete: true},
		{Client: live, Dest: netip.MustParseAddr("8.8.4.4"), Delete: true},
	}, time.Unix(100, 0), marked); err != nil {
		t.Fatal(err)
	}
	retry := "ipset restore -exist\n" +
		"ipset del " + liveName + " 8.8.8.8 -exist\n" +
		"ipset del " + liveName + " 8.8.4.4 -exist\n"
	if got := readPairLog(t, log); !strings.Contains(got, retry) {
		t.Fatalf("live operations not retried in order:\n%s", got)
	}
	if len(marked) != 0 {
		t.Fatalf("stale marks left after deletion: %+v", marked)
	}
}

func TestPairSetReportsKernelFailures(t *testing.T) {
	const name = "z2kd_192.168.1.10"
	for _, op := range []string{"del", "save", "destroy"} {
		t.Run(op, func(t *testing.T) {
			s, log := pairSetStubs(t, name)
			t.Setenv("Z2K_PAIR_FAIL", op+" "+name)
			client := netip.MustParseAddr("192.168.1.10")
			err := s.Apply([]Change{{Client: client, Dest: netip.MustParseAddr("8.8.8.8"), Delete: true}}, time.Unix(100, 0))
			var exit *exec.ExitError
			if !errors.As(err, &exit) || exit.ExitCode() != 2 || !strings.Contains(err.Error(), "simulated kernel failure") {
				t.Fatalf("kernel error not propagated: %v", err)
			}
			if op != "destroy" && strings.Contains(readPairLog(t, log+".exec"), "destroy") {
				t.Fatal("destroy after failed deletion or save")
			}
		})
	}
}
