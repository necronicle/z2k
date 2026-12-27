package domainroute

import (
	"errors"
	"maps"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

// Копия состояния ядра для проверки именно результата, включая срок жизни
// каждой пары. Барьеры позволяют закончить проверку уже после нового DNS.
type kernelModel struct {
	values          map[pair]time.Time
	commits, resets int
	fail, deferMark bool
	check           func(map[markKey]int) repair
	beforeReset     func()
}

func (k *kernelModel) audit(sizes map[markKey]int) repair {
	if k.check == nil {
		return repair{}
	}
	return k.check(sizes)
}
func (k *kernelModel) apply(batch []Change, _ time.Time, marked marks) error {
	k.commits++
	if k.fail {
		return errors.New("ipset rejected batch")
	}
	if k.values == nil {
		k.values = make(map[pair]time.Time)
	}
	for _, ch := range batch {
		p := pair{ch.Client, ch.Dest}
		if ch.Delete {
			delete(k.values, p)
			continue
		}
		k.values[p] = ch.Expiry
		if !k.deferMark && marked != nil {
			marked[markKey{p.client, p.dest.Is6()}] = true
		}
	}
	return nil
}
func (k *kernelModel) replaceAll(batch []Change, now time.Time, marked marks) error {
	k.resets++
	if k.beforeReset != nil {
		k.beforeReset()
	}
	clear(k.values)
	return k.apply(batch, now, marked)
}
func (k *kernelModel) Apply(batch []Change, now time.Time) error { return k.apply(batch, now, nil) }
func (k *kernelModel) ReplaceAll(batch []Change, now time.Time) error {
	return k.replaceAll(batch, now, nil)
}

func routeFixture(t *testing.T) (*routeSync, *kernelModel, *kernelModel) {
	t.Helper()
	dir := t.TempDir()
	opts := Options{DomainPath: filepath.Join(dir, "domains"), ExcludePath: filepath.Join(dir, "excluded")}
	for _, p := range []string{opts.DomainPath, opts.ExcludePath} {
		if err := os.WriteFile(p, []byte("v1\nselected.example\n"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	o := NewObserver(Rules{})
	s := newRouteSync(o, opts)
	pairs, excl := new(kernelModel), new(kernelModel)
	s.pairs, s.exclusions = pairs, excl
	// Загружаем правила без привязки к поддержке IPv6 на машине теста.
	s.lastRefresh = time.Now()
	s.tick()
	return s, pairs, excl
}
func routedDNS(t *testing.T, last byte, ttl uint32) []byte {
	dns := reply(t, []dnsmessage.Resource{aRecord("selected.example", [4]byte{8, 8, 8, last}, ttl)}, nil)
	return ipv4Packet(17, [4]byte{192, 168, 1, 1}, [4]byte{192, 168, 1, 10}, udpDNS(dns))
}

func TestSlowKernelAuditNeverReplaysOldTTL(t *testing.T) {
	s, p, e := routeFixture(t)
	now := time.Now()
	if !s.packet(routedDNS(t, 8, 10), now) {
		t.Fatal("first packet not applied")
	}
	entered, resume := make(chan struct{}), make(chan struct{})
	p.check = func(sizes map[markKey]int) repair {
		close(entered)
		<-resume
		// После проверки роутер потерял оба набора. Старое чтение ещё
		// считает дополнительный адрес лишним, но DNS уже успел его выучить.
		clear(p.values)
		clear(e.values)
		ip := netip.MustParseAddr("8.8.8.9")
		extra := netip.MustParseAddr("8.8.8.7")
		client := netip.MustParseAddr("192.168.1.10")
		p.values[pair{client, extra}] = now
		e.values[pair{networkWide, extra}] = now
		return repair{pairs: true, excl: true, excess: []pair{{client, ip}, {networkWide, ip}, {client, extra}, {networkWide, extra}}}
	}
	done := make(chan struct{})
	go func() { s.tick(); close(done) }()
	<-entered
	renewal, additional := routedDNS(t, 8, 300), routedDNS(t, 9, 120)
	learned := make(chan bool, 1)
	go func() { learned <- s.packet(renewal, now) && s.packet(additional, now) }()
	select {
	case ok := <-learned:
		if !ok {
			t.Error("packet not ready")
		}
	case <-time.After(3 * time.Second):
		t.Error("read-only audit blocked DNS")
	}
	close(resume)
	<-done
	for _, k := range []*kernelModel{p, e} {
		if len(k.values) != 2 {
			t.Fatalf("lost new pair: %v", k.values)
		}
		for key, expiry := range k.values {
			ttl := 300 * time.Second
			if key.dest.String() == "8.8.8.9" {
				ttl = 120 * time.Second
			}
			if key.dest.String() == "8.8.8.7" || !expiry.Equal(now.Add(ttl)) {
				t.Fatalf("stale TTL for %v: %v", key, expiry)
			}
		}
	}
}

func TestDeleteFailureReconcilesOnlyFailedSideWithLatestCache(t *testing.T) {
	for _, which := range []string{"include", "exclude"} {
		t.Run(which, func(t *testing.T) {
			s, p, e := routeFixture(t)
			failed, healthy, path := p, e, s.opts.DomainPath
			if which == "exclude" {
				failed, healthy, path = e, p, s.opts.ExcludePath
			}
			s.packet(routedDNS(t, 8, 80), time.Now())
			failed.fail = true
			if err := os.WriteFile(path, []byte("v1\n"), 0600); err != nil {
				t.Fatal(err)
			}
			s.tick()
			if s.o.status().Active || len(failed.values) != 1 {
				t.Fatal("failed delete was acknowledged")
			}
			failed.fail = false
			if err := os.WriteFile(path, []byte("v1\nselected.example\n"), 0600); err != nil {
				t.Fatal(err)
			}
			failed.beforeReset = func() {
				if s.mu.TryLock() {
					s.mu.Unlock()
					t.Error("reconcile can race a new DNS update")
				}
				if !s.o.mu.TryLock() {
					t.Fatal("cache lock held during kernel write")
				}
				s.o.mu.Unlock()
			}
			s.tick()
			if !s.o.status().Active || len(failed.values) != 0 || failed.resets != 1 || healthy.resets != 0 || len(healthy.values) != 1 {
				t.Fatalf("bad repair %s: failed=%+v healthy=%+v status=%+v", which, failed, healthy, s.o.status())
			}
			if !s.packet(routedDNS(t, 9, 60), time.Now()) || len(failed.values) != 1 {
				t.Fatal("learning did not recover")
			}
		})
	}
}

func TestUnchangedTickDoesNotRewriteAndPeriodicRefreshRepairs(t *testing.T) {
	s, p, e := routeFixture(t)
	if !s.packet(routedDNS(t, 8, 120), time.Now()) {
		t.Fatal("initial packet")
	}
	saved := maps.Clone(p.values)
	s.tick()
	if p.commits != 1 || e.commits != 1 {
		t.Fatal("rewrote unchanged kernel state")
	}
	for key, ttl := range p.values {
		p.values[key] = ttl.Add(-time.Minute)
	}
	s.lastRefresh = time.Now().Add(-time.Minute)
	s.tick()
	if !maps.Equal(saved, p.values) || p.commits != 2 || e.commits != 2 || p.resets+e.resets != 0 {
		t.Fatal("periodic refresh failed")
	}
	s.maintain([]netip.Addr{netip.MustParseAddr("8.8.8.8")}, nil, nil, false, nil)
	if len(p.values) != 0 || len(s.o.cache.setSizes) != 0 {
		t.Fatal("router-owned destination still counted")
	}
}

func TestRulesFileChangesAndInvalidUpdates(t *testing.T) {
	path := filepath.Join(t.TempDir(), "domains")
	var f ruleFile
	r, err := f.read(path, true)
	if err != nil || r == nil || r.Len() != 0 {
		t.Fatal("missing exclusion list")
	}
	write := func(data string) {
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("v1\none.example\n")
	if r, err = f.read(path, false); err != nil || r == nil || !r.Match("one.example") {
		t.Fatal("initial read")
	}
	if r, err = f.read(path, false); err != nil || r != nil {
		t.Fatal("unchanged file parsed again")
	}
	write("v1\ntwo.example\n")
	if r, err = f.read(path, false); err != nil || r == nil || !r.Match("two.example") {
		t.Fatal("same-size update missed")
	}
	write("bad")
	if _, err = f.read(path, false); err == nil {
		t.Fatal("invalid rules accepted")
	}
	write("v1\ntwo.example\n")
	if r, err = f.read(path, false); err != nil || r != nil {
		t.Fatal("invalid input discarded good rules")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if r, err = f.read(path, true); err != nil || r == nil || r.Len() != 0 {
		t.Fatal("deleted exclusion rules still active")
	}
}

func TestPacketWithDeferredMarkIsNotCountedAsReady(t *testing.T) {
	s, p, _ := routeFixture(t)
	p.deferMark = true
	if s.packet(routedDNS(t, 8, 60), time.Now()) {
		t.Fatal("unmarked packet counted as ready")
	}
}

func TestExpiredAnswersDoNotResurrectAfterBacklogOrAudit(t *testing.T) {
	s, p, e := routeFixture(t)
	frame := routedDNS(t, 8, 1)
	if s.packet(frame, time.Now().Add(-2*time.Second)) || len(p.values)+len(e.values) != 0 || s.o.status().Pairs != 0 {
		t.Fatal("expired packet learned from backlog")
	}
	synctest.Test(t, func(t *testing.T) {
		if !s.packet(frame, time.Now()) {
			t.Fatal("live packet not learned")
		}
		p.check = func(map[markKey]int) repair {
			time.Sleep(2 * time.Second)
			return repair{pairs: true, excl: true}
		}
		s.audit()
		if len(p.values)+len(e.values) != 0 || s.o.status().Pairs != 0 {
			t.Fatal("audit restored expired address")
		}
	})
}

func TestExpiredChangeNeverEmitsAnAdd(t *testing.T) {
	set, log := pairSetStubs(t, "")
	now := time.Unix(100, 0)
	ch := []Change{{Client: netip.MustParseAddr("192.168.1.10"), Dest: netip.MustParseAddr("8.8.8.8"), Expiry: now}}
	if err := set.Apply(ch, now); err != nil {
		t.Fatal(err)
	}
	if err := (ExclSet{Binary: set.Binary}).Apply(ch, now); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(log)
	if err != nil || strings.Contains(string(data), "ipset add ") || strings.Count(string(data), "ipset del ") != 2 {
		t.Fatalf("unexpected restore: %s, %v", data, err)
	}
}

func TestHealthyAuditDoesNotMaskBrokenCapture(t *testing.T) {
	s, _, _ := routeFixture(t)
	s.o.captureFailed(errors.New("capture failed"))
	s.tick()
	if status := s.o.status(); status.Active || status.Error != "capture failed" {
		t.Fatalf("lost capture error: %+v", status)
	}
	s.packet(routedDNS(t, 8, 20), time.Now())
	if status := s.o.status(); !status.Active || status.Error != "" {
		t.Fatalf("stale capture error: %+v", status)
	}
}
