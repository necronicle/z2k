package domainroute

import (
	"net/netip"
	"os"
	"testing"
	"time"
)

func TestCacheSnapshotPreservesEntriesAfterCacheMutates(t *testing.T) {
	r, _ := ParseRules([]byte("v1\na.example\nb.example\n"))
	now := time.Unix(100, 0)
	client := netip.MustParseAddr("192.168.1.10")
	v4 := netip.MustParseAddr("8.8.8.8")
	v6 := netip.MustParseAddr("2606:4700:4700::1111")
	for _, tc := range []struct {
		name       string
		newCache   func(Rules) *Cache
		pairClient netip.Addr
	}{
		{"routes", NewCache, client},
		{"exclusions", NewExclusionCache, networkWide},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := tc.newCache(r)
			c.Observe(client, "a.example", []Answer{{v4, time.Minute}, {v6, time.Minute}}, now)
			c.Observe(client, "b.example", []Answer{{v4, time.Minute}}, now)
			s := c.snapshot()
			c.removePair(pair{tc.pairClient, v4})
			c.Observe(client, "a.example", []Answer{{v6, 2 * time.Minute}}, now)
			if c.setSizes[markKey{tc.pairClient, true}] != 1 || len(c.setSizes) != 1 || c.justifications != 1 {
				t.Fatalf("pair removal left stale counts: justifications=%d sets=%v",
					c.justifications, c.setSizes)
			}

			path := t.TempDir() + "/pairs.v1"
			if err := s.save(path); err != nil {
				t.Fatal(err)
			}
			if err := c.Load(path, now); err != nil {
				t.Fatal(err)
			}
			if c.justifications != 3 || c.clientPairs[tc.pairClient] != 2 ||
				len(c.setSizes) != 2 || c.setSizes[markKey{tc.pairClient, false}] != 1 ||
				c.setSizes[markKey{tc.pairClient, true}] != 1 {
				t.Fatalf("load restored wrong counts: justifications=%d clients=%v sets=%v",
					c.justifications, c.clientPairs, c.setSizes)
			}
			all := c.allCurrent()
			if len(all) != 2 {
				t.Fatalf("restored %d pairs, want two", len(all))
			}
			for _, ch := range all {
				if ch.Client != tc.pairClient || !ch.Expiry.Equal(now.Add(time.Minute)) {
					t.Fatalf("snapshot read a later update: %+v", ch)
				}
			}
		})
	}
}

func TestSnapshotLoadCountsDistinctValidEntries(t *testing.T) {
	r, _ := ParseRules([]byte("v1\na.example\n"))
	c := NewCache(r)
	now := time.Unix(100, 0)
	oldClient := netip.MustParseAddr("192.168.1.2")
	c.Observe(oldClient, "a.example", []Answer{{netip.MustParseAddr("1.1.1.1"), time.Minute}}, now)
	path := t.TempDir() + "/pairs.v1"
	raw := []byte(`{"Version":1,"Entries":[
		{"Client":"192.168.1.10","Dest":"8.8.8.8","Name":"a.example","Expiry":120},
		{"Client":"192.168.1.10","Dest":"8.8.8.8","Name":"a.example","Expiry":130},
		{"Client":"192.168.1.10","Dest":"invalid","Name":"a.example","Expiry":130},
		{"Client":"192.168.1.11","Dest":"8.8.4.4","Name":"a.example","Expiry":100},
		{"Client":"192.168.1.11","Dest":"8.8.4.4","Name":"b.example","Expiry":130}
	]}`)
	if err := os.WriteFile(path, raw, 0600); err != nil {
		t.Fatal(err)
	}
	if err := c.Load(path, now); err != nil {
		t.Fatal(err)
	}
	client := netip.MustParseAddr("192.168.1.10")
	all := c.allCurrent()
	if len(all) != 1 || all[0].Client != client || all[0].Expiry.Unix() != 130 {
		t.Fatalf("duplicate or invalid entries restored incorrectly: %+v", all)
	}
	if c.justifications != 1 || len(c.clientPairs) != 1 || c.clientPairs[client] != 1 ||
		len(c.setSizes) != 1 || c.setSizes[markKey{client, false}] != 1 {
		t.Fatalf("load left stale counts: justifications=%d clients=%v sets=%v",
			c.justifications, c.clientPairs, c.setSizes)
	}
}
