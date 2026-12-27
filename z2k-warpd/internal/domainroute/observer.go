package domainroute

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

type Status struct {
	DNSCapture DNSCaptureStatus `json:"dns_capture"`
	Active     bool             `json:"active"`
	Rules      int              `json:"rules"`
	Pairs      int              `json:"pairs"`
	Skipped    uint64           `json:"skipped"`
	Overflow   uint64           `json:"overflow"`
	Error      string           `json:"error,omitempty"`
	// Исключения: домены «никогда через WARP» и сколько их адресов в наборе.
	ExclRules int `json:"excl_rules"`
	ExclPairs int `json:"excl_pairs"`
	// Ответы по IPv6 на домены из списков, устройство которых не нашлось в
	// таблице соседей: маршрут в WARP для них не поставлен.
	Unmapped uint64 `json:"unmapped"`
}

type Options struct {
	DomainPath, SnapshotPath, StatusPath string
	PairSet                              PairSet
	// Исключения. Пустой ExcludePath — выключены; отсутствующий файл — пустой
	// список, а не ошибка: исключений у большинства нет.
	ExcludePath, ExcludeSnapshotPath string
	ExclSet                          ExclSet
}

var ErrObserverAlreadyRunning = errors.New("domain observer is already running")

type Observer struct {
	dnsCapture dnsCaptureStats
	mu         sync.Mutex
	decoder    *PacketDecoder
	cache      *Cache
	excl       *Cache
	local      map[netip.Addr]struct{}
	neigh      *neighbors
	// noV6 — ядро без IPv6: ответы AAAA не учим, IPv6-наборов нет.
	noV6         bool
	active       bool
	overflow     uint64
	unmapped     uint64
	lastError    string
	captureError string
}

func NewObserver(r Rules) *Observer {
	none, _ := ParseRules([]byte("v1\n"))
	return &Observer{decoder: NewPacketDecoder(), cache: NewCache(r), excl: NewExclusionCache(none), local: make(map[netip.Addr]struct{}), neigh: newNeighbors()}
}

func (o *Observer) SetLocalAddresses(addresses []netip.Addr) []Change {
	o.mu.Lock()
	defer o.mu.Unlock()
	local := make(map[netip.Addr]struct{}, len(addresses))
	for _, ip := range addresses {
		// Свои адреса роутера обоих семейств: имя, указывающее на сам роутер,
		// в туннель уводить нельзя.
		local[ip.WithZone("")] = struct{}{}
	}
	if maps.Equal(local, o.local) {
		return nil
	}
	o.local = local
	var changes []Change
	for k := range o.cache.pairs {
		if _, owned := o.local[k.dest]; owned {
			o.cache.removePair(k)
			changes = append(changes, Change{Client: k.client, Dest: k.dest, Delete: true})
		}
	}
	return changes
}

func routerAddresses() []netip.Addr {
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return nil
	}
	result := make([]netip.Addr, 0, len(addrs))
	for _, addr := range addrs {
		ipnet, ok := addr.(*net.IPNet)
		if !ok {
			continue
		}
		if ip, ok := netip.AddrFromSlice(ipnet.IP); ok {
			result = append(result, ip.Unmap())
		}
	}
	return result
}

func (o *Observer) Process(packet []byte, now time.Time) []Change {
	include, _ := o.ProcessAll(packet, now)
	return include
}

// ProcessAll разбирает ответ DNS один раз и отдаёт изменения обоим наборам:
// маршрутизации в WARP и исключений.
func (o *Observer) ProcessAll(packet []byte, now time.Time) (include, exclude []Change) {
	return o.processAll(packet, now, 0)
}

func (o *Observer) processAll(packet []byte, now time.Time, age time.Duration) (include, exclude []Change) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.captureError = ""
	if len(packet) > maxDNSFrame+60 {
		o.overflow++
		return nil, nil
	}
	client, payload, transport := o.decoder.Push(packet, now)
	if !client.IsValid() || len(payload) == 0 {
		return nil, nil
	}
	name, answers, err := ParseReply(payload, transport)
	if err != nil {
		return nil, nil
	}
	filtered := answers[:0]
	for _, answer := range answers {
		if _, local := o.local[answer.IP]; answer.TTL > age && !local && !(o.noV6 && answer.IP.Is6()) {
			filtered = append(filtered, answer)
		}
	}
	exclude = o.excl.Observe(client, name, filtered, now)
	if client.Is6() {
		// Наборы маршрутизации — на IPv4 устройства. Соседей спрашиваем только
		// ради домена из списков: остальные ответы DNS их не касаются.
		if !o.cache.rules.Match(name) {
			return nil, exclude
		}
		v4, ok := o.neigh.ipv4For(client, now)
		if !ok {
			o.unmapped++
			return nil, exclude
		}
		client = v4
	}
	return o.cache.Observe(client, name, filtered, now), exclude
}

func (o *Observer) ReplaceExclusions(r Rules, now time.Time) []Change {
	o.mu.Lock()
	defer o.mu.Unlock()
	return o.excl.ReplaceRules(r, now)
}

func (o *Observer) ReplaceRules(r Rules, now time.Time) []Change {
	o.mu.Lock()
	defer o.mu.Unlock()
	return o.cache.ReplaceRules(r, now)
}

func (o *Observer) status() Status {
	capture := o.dnsCapture.snapshot()
	o.mu.Lock()
	defer o.mu.Unlock()
	active, detail := o.active, o.lastError
	if o.captureError != "" {
		active, detail = false, o.captureError
	}
	return Status{
		DNSCapture: capture, Active: active, Error: detail,
		Rules: o.cache.rules.Len(), Pairs: o.cache.Len(), Skipped: o.cache.Skipped(),
		Overflow: o.overflow, ExclRules: o.excl.rules.Len(),
		ExclPairs: o.excl.Len(), Unmapped: o.unmapped,
	}
}

// Успешная проверка ipset сама по себе не означает, что захват DNS
// восстановился. Следующий полученный пакет подтверждает восстановление.
func (o *Observer) captureFailed(err error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.captureError = err.Error()
}

func (o *Observer) setState(active bool, err error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.active = active
	if err == nil {
		o.lastError = ""
	} else {
		o.lastError = err.Error()
	}
}

func writeStatus(path string, s Status) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, b, 0600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (o *Observer) Run(ctx context.Context, opts Options) error {
	if opts.DomainPath == "" || opts.SnapshotPath == "" || opts.StatusPath == "" {
		return errors.New("missing observer path")
	}
	if err := os.MkdirAll(filepath.Dir(opts.StatusPath), 0700); err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(filepath.Dir(opts.StatusPath), "observer.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return ErrObserverAlreadyRunning
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	syncer := newRouteSync(o, opts)
	if err := syncer.start(); err != nil {
		o.setState(false, err)
		_ = writeStatus(opts.StatusPath, o.status())
		return err
	}
	stop, err := receivePackets(ctx, syncer.packet, o.captureFailed, &o.dnsCapture)
	if err != nil {
		o.setState(false, err)
		_ = writeStatus(opts.StatusPath, o.status())
		return err
	}
	_ = writeStatus(opts.StatusPath, o.status())
	tick := time.NewTicker(5 * time.Second)
	defer tick.Stop()
	lastSave := time.Now()
	for {
		select {
		case <-ctx.Done():
			// Сначала дождаться уже принятых ответов и только потом снимать кэш.
			stop()
			o.setState(false, syncer.save())
			_ = writeStatus(opts.StatusPath, o.status())
			return nil
		case <-tick.C:
			syncer.tick()
			if time.Since(lastSave) >= 15*time.Second {
				if err := syncer.save(); err != nil {
					o.setState(false, err)
				}
				lastSave = time.Now()
			}
			_ = writeStatus(opts.StatusPath, o.status())
		}
	}
}
