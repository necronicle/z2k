package domainroute

import (
	"fmt"
	"net/netip"
	"testing"
	"time"
)

func BenchmarkCacheFill(b *testing.B) {
	const name = "selected.example"
	rules, err := ParseRules([]byte("v1\n" + name + "\n"))
	if err != nil {
		b.Fatal(err)
	}
	now := time.Unix(100, 0)
	for _, size := range []int{1000, MaxPairs} {
		b.Run(fmt.Sprintf("%d_pairs", size), func(b *testing.B) {
			type observation struct {
				client netip.Addr
				answer [1]Answer
			}
			input := make([]observation, size)
			for i := range input {
				input[i] = observation{
					client: netip.AddrFrom4([4]byte{10, 0, 0, byte(i%MaxClients + 1)}),
					answer: [1]Answer{{
						IP:  netip.AddrFrom4([4]byte{8, 8, byte(i >> 8), byte(i)}),
						TTL: time.Minute,
					}},
				}
			}
			b.ReportAllocs()
			for b.Loop() {
				cache := NewCache(rules)
				for _, entry := range input {
					cache.Observe(entry.client, name, entry.answer[:], now)
				}
				if cache.Len() != size {
					b.Fatalf("cache contains %d pairs, want %d", cache.Len(), size)
				}
			}
		})
	}
}

func BenchmarkCacheSharedAddress(b *testing.B) {
	r, _ := ParseRules([]byte("v1\n*.cdn.example\n"))
	now := time.Now()
	client := netip.MustParseAddr("192.168.1.2")
	answer := []Answer{{IP: netip.MustParseAddr("8.8.8.8"), TTL: time.Minute}}
	names := make([]string, 4096)
	for i := range names {
		names[i] = fmt.Sprintf("cdn%d.cdn.example", i)
	}
	for b.Loop() {
		c := NewCache(r)
		for _, name := range names {
			c.Observe(client, name, answer, now)
		}
		if c.Len() != 1 {
			b.Fatal("shared address missing")
		}
	}
}

func BenchmarkWildcardMiss(b *testing.B) {
	rules := Rules{wild: map[string]struct{}{}}
	for i := range MaxRules {
		rules.wild[fmt.Sprintf("x%d.example", i)] = struct{}{}
	}
	for b.Loop() {
		if rules.Match("test.cdn.example") {
			b.Fatal("false positive")
		}
	}
}
