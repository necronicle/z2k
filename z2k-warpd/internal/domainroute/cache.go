package domainroute

import (
	"net/netip"
	"time"
)

const MaxPairs = 8192
const MaxClients = 128
const maxJustifications = 16384

type pair struct{ client, dest netip.Addr }
type pairState struct {
	names  map[string]time.Time
	expiry time.Time // максимальный срок среди доменов, указывающих на этот адрес
}
type Change struct {
	Client, Dest netip.Addr
	Expiry       time.Time
	Delete       bool
}
type Cache struct {
	rules          Rules
	pairs          map[pair]*pairState
	clientPairs    map[netip.Addr]int
	setSizes       map[markKey]int
	justifications int
	nextExpiry     time.Time // нижняя граница срока ближайшей очистки
	skipped        uint64
	// global — кэш исключений: адрес действует на всю сеть, поэтому пара одна
	// на адрес (клиент — networkWide), а не на (клиент, адрес).
	global bool
}

// lanClient6 — устройство локальной сети, спросившее DNS по IPv6: адрес
// канального уровня, ULA или глобальный из префикса сети (захват DNS стоит
// только на выходах в локальную сеть).
func lanClient6(ip netip.Addr) bool {
	return ip.Is6() && !ip.Is4In6() && (ip.IsLinkLocalUnicast() || ip.IsGlobalUnicast())
}

// networkWide — клиент пар в кэше исключений.
var networkWide = netip.IPv4Unspecified()

func NewCache(r Rules) *Cache {
	c := &Cache{rules: r}
	c.resetPairs()
	return c
}

func (c *Cache) resetPairs() {
	c.pairs = make(map[pair]*pairState)
	c.clientPairs = make(map[netip.Addr]int)
	c.setSizes = make(map[markKey]int)
	c.justifications = 0
	c.nextExpiry = time.Time{}
}

// NewExclusionCache — кэш доменов-исключений: адрес, который спросил любой
// клиент сети, идёт мимо WARP для всех.
func NewExclusionCache(r Rules) *Cache {
	c := NewCache(r)
	c.global = true
	return c
}
func (c *Cache) Len() int        { return len(c.pairs) }
func (c *Cache) Skipped() uint64 { return c.skipped }

func (c *Cache) Observe(client netip.Addr, name string, answers []Answer, now time.Time) []Change {
	if !c.rules.Match(name) {
		return nil
	}
	if _, err := clientSet(client); err != nil && !(c.global && lanClient6(client)) {
		return nil
	}
	if c.global {
		// Исключению IPv4 устройства не нужен: годится и спросившее по IPv6.
		client = networkWide
	}
	var changes []Change
	for _, a := range answers {
		if !EligibleDestination(a.IP) || a.TTL <= 0 {
			continue
		}
		k := pair{client, a.IP}
		before, after := c.learn(k, name, now.Add(min(a.TTL, time.Hour)))
		if !after.Equal(before) {
			changes = append(changes, Change{Client: client, Dest: a.IP, Expiry: after})
		}
	}
	return changes
}

func (c *Cache) schedule(exp time.Time) {
	if c.nextExpiry.IsZero() || exp.Before(c.nextExpiry) {
		c.nextExpiry = exp
	}
}

// При продлении достаточно обновить максимум. Перебираем имена одной
// пары, только если DNS сократил срок домена, задававшего этот максимум.
func (c *Cache) learn(k pair, name string, exp time.Time) (before, after time.Time) {
	entry := c.pairs[k]
	var old time.Time
	if entry != nil {
		old = entry.names[name]
	}
	if old.IsZero() {
		if c.justifications >= maxJustifications || (entry == nil && (len(c.pairs) >= MaxPairs ||
			(c.clientPairs[k.client] == 0 && len(c.clientPairs) >= MaxClients))) {
			c.skipped++
			return before, before
		}
		if entry == nil {
			entry = &pairState{names: make(map[string]time.Time)}
			c.pairs[k] = entry
			c.clientPairs[k.client]++
			c.setSizes[markKey{k.client, k.dest.Is6()}]++
		}
		c.justifications++
	}
	before = entry.expiry
	entry.names[name] = exp
	c.schedule(exp)
	if exp.After(before) {
		entry.expiry = exp
	} else if old.Equal(before) && exp.Before(before) {
		entry.expiry = latest(entry.names)
	}
	return before, entry.expiry
}

func (c *Cache) removePair(k pair) {
	entry, exists := c.pairs[k]
	if !exists {
		return
	}
	delete(c.pairs, k)
	c.justifications -= len(entry.names)
	if c.clientPairs[k.client] == 1 {
		delete(c.clientPairs, k.client)
	} else {
		c.clientPairs[k.client]--
	}
	key := markKey{k.client, k.dest.Is6()}
	if c.setSizes[key] == 1 {
		delete(c.setSizes, key)
	} else {
		c.setSizes[key]--
	}
}

func latest(names map[string]time.Time) time.Time {
	var max time.Time
	for _, exp := range names {
		if exp.After(max) {
			max = exp
		}
	}
	return max
}

func (c *Cache) ReplaceRules(r Rules, now time.Time) []Change {
	c.rules = r
	return c.clean(now, true)
}
func (c *Cache) Expire(now time.Time) []Change {
	if c.nextExpiry.IsZero() || now.Before(c.nextExpiry) {
		return nil
	}
	return c.clean(now, false)
}

func (c *Cache) clean(now time.Time, checkRules bool) []Change {
	var changes []Change
	c.nextExpiry = time.Time{}
	for k, entry := range c.pairs {
		before := entry.expiry
		var after time.Time
		for name, exp := range entry.names {
			if !exp.After(now) || (checkRules && !c.rules.Match(name)) {
				delete(entry.names, name)
				c.justifications--
				continue
			}
			c.schedule(exp)
			if exp.After(after) {
				after = exp
			}
		}
		entry.expiry = after
		if len(entry.names) == 0 {
			c.removePair(k)
			changes = append(changes, Change{Client: k.client, Dest: k.dest, Delete: true})
		} else if !after.Equal(before) {
			changes = append(changes, Change{Client: k.client, Dest: k.dest, Expiry: after})
		}
	}
	return changes
}

func (c *Cache) All(now time.Time) []Change {
	c.Expire(now)
	return c.allCurrent()
}

func (c *Cache) allCurrent() []Change {
	changes := make([]Change, 0, len(c.pairs))
	for k, entry := range c.pairs {
		changes = append(changes, Change{Client: k.client, Dest: k.dest, Expiry: entry.expiry})
	}
	return changes
}
