package domainroute

import (
	"net/netip"
	"testing"
	"time"
)

func TestCacheScopesPairsToClientAndKeepsSharedJustification(t *testing.T) {
	r, err := ParseRules([]byte("v1\na.example\nb.example\n"))
	if err != nil {
		t.Fatal(err)
	}
	c := NewCache(r)
	now := time.Unix(100, 0)
	a := netip.MustParseAddr("192.168.1.10")
	b := netip.MustParseAddr("192.168.1.11")
	ip := netip.MustParseAddr("8.8.8.8")
	if got := c.Observe(a, "a.example", []Answer{{ip, 20 * time.Second}}, now); len(got) != 1 || got[0].Delete {
		t.Fatalf("first pair: %+v", got)
	}
	if got := c.Observe(b, "a.example", []Answer{{ip, 20 * time.Second}}, now); len(got) != 1 || got[0].Client != b {
		t.Fatalf("second client: %+v", got)
	}
	if got := c.Observe(a, "b.example", []Answer{{ip, 30 * time.Second}}, now); len(got) != 1 || got[0].Delete {
		t.Fatalf("longer shared expiry: %+v", got)
	}
	r, _ = ParseRules([]byte("v1\nb.example\n"))
	changes := c.ReplaceRules(r, now)
	for _, ch := range changes {
		if ch.Client == a && ch.Delete {
			t.Fatal("removed shared pair")
		}
	}
	if c.Len() != 1 {
		t.Fatalf("wanted one retained pair, got %d", c.Len())
	}
	if c.justifications != 1 || c.clientPairs[a] != 1 || len(c.clientPairs) != 1 ||
		c.setSizes[markKey{a, false}] != 1 || len(c.setSizes) != 1 {
		t.Fatalf("rule cleanup left stale counts: justifications=%d clients=%v sets=%v",
			c.justifications, c.clientPairs, c.setSizes)
	}
	r, _ = ParseRules([]byte("v1\n"))
	changes = c.ReplaceRules(r, now)
	if len(changes) != 1 || !changes[0].Delete || c.Len() != 0 {
		t.Fatalf("not deleted after both names removed: %+v", changes)
	}
}

func TestCacheJustificationCapDoesNotLeaveEmptyRoute(t *testing.T) {
	r, _ := ParseRules([]byte("v1\n*.example.com\n"))
	c := NewCache(r)
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	answers := make([]Answer, MaxPairs-1)
	for i := range answers {
		answers[i] = Answer{netip.AddrFrom4([4]byte{8, 8, byte(i >> 8), byte(i)}), 10 * time.Second}
	}
	c.Observe(client, "a.example.com", answers, now)
	for i := range answers {
		answers[i].TTL = time.Minute
	}
	c.Observe(client, "b.example.com", answers, now)
	c.Observe(client, "c.example.com", answers[:1], now)
	c.Observe(client, "d.example.com", answers[:1], now)
	if c.justifications != maxJustifications {
		t.Fatalf("want %d justifications, got %d", maxJustifications, c.justifications)
	}
	other := netip.MustParseAddr("192.168.1.11")
	newAnswer := []Answer{{netip.MustParseAddr("1.1.1.1"), time.Minute}}
	got := c.Observe(other, "new.example.com", newAnswer, now)
	if len(got) != 0 || c.Len() != MaxPairs-1 || c.Skipped() != 1 {
		t.Fatalf("cap left empty pair: changes=%+v pairs=%d", got, c.Len())
	}
	answers[0].TTL = 2 * time.Minute
	if got := c.Observe(client, "b.example.com", answers[:1], now); len(got) != 1 || c.justifications != maxJustifications {
		t.Fatalf("existing justification not refreshed at capacity: %+v", got)
	}
	if got := c.Expire(now.Add(10 * time.Second)); len(got) != 0 || c.Len() != MaxPairs-1 ||
		c.justifications != maxJustifications-len(answers) {
		t.Fatalf("partial expiry changed routes or left stale counts: changes=%d pairs=%d justifications=%d",
			len(got), c.Len(), c.justifications)
	}
	if got := c.Observe(other, "new.example.com", newAnswer, now.Add(10*time.Second)); len(got) != 1 || c.Len() != MaxPairs {
		t.Fatalf("expired justifications did not free capacity: changes=%+v pairs=%d", got, c.Len())
	}
}

func TestCacheCapsDistinctClientsToBoundFirewallRules(t *testing.T) {
	r, _ := ParseRules([]byte("v1\nselected.example\n"))
	c := NewCache(r)
	now := time.Unix(100, 0)
	ip := netip.MustParseAddr("8.8.8.8")
	for i := 1; i <= MaxClients; i++ {
		client := netip.AddrFrom4([4]byte{10, 0, 0, byte(i)})
		if got := c.Observe(client, "selected.example", []Answer{{ip, 10 * time.Second}}, now); len(got) != 1 {
			t.Fatalf("client %d rejected", i)
		}
	}
	newClient := netip.AddrFrom4([4]byte{10, 0, 0, MaxClients + 1})
	if got := c.Observe(newClient, "selected.example", []Answer{{ip, 10 * time.Second}}, now); len(got) != 0 || c.Len() != MaxClients {
		t.Fatalf("extra client admitted: %+v pairs=%d", got, c.Len())
	}
	firstClient := netip.MustParseAddr("10.0.0.1")
	secondIP := netip.MustParseAddr("1.1.1.1")
	if got := c.Observe(firstClient, "selected.example", []Answer{{secondIP, 10 * time.Second}}, now); len(got) != 1 {
		t.Fatalf("extra pair for admitted client rejected: %+v", got)
	}
	c.removePair(pair{firstClient, ip})
	if got := c.Observe(newClient, "selected.example", []Answer{{ip, 10 * time.Second}}, now); len(got) != 0 {
		t.Fatalf("client with one remaining pair freed a slot: %+v", got)
	}
	c.removePair(pair{firstClient, secondIP})
	c.removePair(pair{firstClient, secondIP})
	if got := c.Observe(newClient, "selected.example", []Answer{{ip, 10 * time.Second}}, now); len(got) != 1 ||
		c.justifications != MaxClients || len(c.clientPairs) != MaxClients {
		t.Fatalf("last pair did not free client slot: changes=%+v justifications=%d clients=%d",
			got, c.justifications, len(c.clientPairs))
	}
}

func TestCacheRejectsNonLANClient(t *testing.T) {
	r, _ := ParseRules([]byte("v1\nselected.example\n"))
	c := NewCache(r)
	got := c.Observe(netip.MustParseAddr("8.8.4.4"), "selected.example",
		[]Answer{{netip.MustParseAddr("1.1.1.1"), time.Minute}}, time.Unix(100, 0))
	if len(got) != 0 || c.Len() != 0 {
		t.Fatalf("public source admitted: %+v", got)
	}
}

func TestCacheExpiryLimitsAndZeroTTL(t *testing.T) {
	r, _ := ParseRules([]byte("v1\na.example\n"))
	c := NewCache(r)
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	ip := netip.MustParseAddr("8.8.8.8")
	if got := c.Observe(client, "a.example", []Answer{{ip, 0}}, now); len(got) != 0 {
		t.Fatalf("zero TTL: %+v", got)
	}
	got := c.Observe(client, "a.example", []Answer{{ip, 2 * time.Hour}}, now)
	if len(got) != 1 || !got[0].Expiry.Equal(now.Add(time.Hour)) {
		t.Fatalf("TTL cap: %+v", got)
	}
	if got := c.Expire(now.Add(59 * time.Minute)); len(got) != 0 {
		t.Fatalf("expired early: %+v", got)
	}
	if got := c.Expire(now.Add(time.Hour)); len(got) != 1 || !got[0].Delete {
		t.Fatalf("not expired: %+v", got)
	}
	if c.justifications != 0 || len(c.clientPairs) != 0 || len(c.setSizes) != 0 {
		t.Fatalf("expiry left stale counts: justifications=%d clients=%v sets=%v",
			c.justifications, c.clientPairs, c.setSizes)
	}
}

func TestSnapshotRestoresOnlyCurrentlySelectedAndUnexpiredNames(t *testing.T) {
	r, _ := ParseRules([]byte("v1\na.example\nb.example\n"))
	c := NewCache(r)
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	c.Observe(client, "a.example", []Answer{{netip.MustParseAddr("8.8.8.8"), 20 * time.Second}}, now)
	c.Observe(client, "b.example", []Answer{{netip.MustParseAddr("1.1.1.1"), 10 * time.Second}}, now)
	path := t.TempDir() + "/pairs.v1"
	if err := c.Save(path); err != nil {
		t.Fatal(err)
	}
	r, _ = ParseRules([]byte("v1\na.example\n"))
	restored := NewCache(r)
	if err := restored.Load(path, now.Add(11*time.Second)); err != nil {
		t.Fatal(err)
	}
	if restored.Len() != 1 {
		t.Fatalf("restored %d pairs, wanted one", restored.Len())
	}
	if err := restored.Load(path, now.Add(21*time.Second)); err != nil {
		t.Fatal(err)
	}
	if restored.Len() != 0 {
		t.Fatalf("restored expired pair: %d", restored.Len())
	}
}

func TestSharedAddressShorterTTLAndCleanupDeadline(t *testing.T) {
	rules, _ := ParseRules([]byte("v1\n*.cdn.example\n"))
	c := NewCache(rules)
	now := time.Unix(100, 0)
	client, dest := netip.MustParseAddr("192.168.1.1"), netip.MustParseAddr("8.8.8.8")
	put := func(name string, d time.Duration) []Change { return c.Observe(client, name, []Answer{{dest, d}}, now) }
	put("a.cdn.example", time.Minute)
	put("b.cdn.example", 2*time.Minute)
	if got := put("b.cdn.example", time.Second); len(got) != 1 || !got[0].Expiry.Equal(now.Add(time.Minute)) {
		t.Fatalf("old maximum left: %+v", got)
	}
	if got := c.Expire(now.Add(time.Second)); len(got) != 0 || c.justifications != 1 || !c.nextExpiry.Equal(now.Add(time.Minute)) {
		t.Fatalf("deadline after partial expiry: %v, %+v", c.nextExpiry, got)
	}
	put("a.cdn.example", 3*time.Minute)
	if got := c.Expire(now.Add(time.Minute)); len(got) != 0 || !c.nextExpiry.Equal(now.Add(3*time.Minute)) {
		t.Fatal("renewal expired prematurely")
	}
	if got := c.Expire(now.Add(3 * time.Minute)); len(got) != 1 || !got[0].Delete || !c.nextExpiry.IsZero() {
		t.Fatalf("final expiry: %+v", got)
	}
}
