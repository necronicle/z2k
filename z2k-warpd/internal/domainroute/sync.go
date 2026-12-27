package domainroute

import (
	"bytes"
	"errors"
	"maps"
	"net/netip"
	"os"
	"sync"
	"time"
)

// Один порядок для изменений кэша и ядра. Не берём mu на чтение правил,
// диагностические команды, сериализацию или запись файлов. Observer.mu
// защищает только данные наблюдателя и свободен во время ipset/iptables.
type routeSync struct {
	mu                sync.Mutex
	o                 *Observer
	opts              Options
	pairs             pairWriter
	exclusions        exclusionWriter
	marked            marks
	pairErr, exclErr  error
	domains, excluded ruleFile
	lastRefresh       time.Time
}

type pairWriter interface {
	audit(map[markKey]int) repair
	apply([]Change, time.Time, marks) error
	replaceAll([]Change, time.Time, marks) error
}
type exclusionWriter interface {
	Apply([]Change, time.Time) error
	ReplaceAll([]Change, time.Time) error
}

func newRouteSync(o *Observer, opts Options) *routeSync {
	if opts.PairSet.MACOf == nil {
		opts.PairSet.MACOf = func(client netip.Addr) (string, bool) { return o.neigh.macFor(client, time.Now()) }
	}
	return &routeSync{o: o, opts: opts, pairs: opts.PairSet, exclusions: opts.ExclSet, marked: make(marks)}
}

// Сравниваем содержимое, чтобы не пропустить замену файлом того же
// размера за одну секунду. При ошибке продолжают действовать старые правила.
type ruleFile struct{ data []byte }

func (f *ruleFile) read(path string, optional bool) (*Rules, error) {
	data, err := os.ReadFile(path)
	if optional && os.IsNotExist(err) {
		data, err = []byte("v1\n"), nil
	}
	if err != nil {
		return nil, err
	}
	if f.data != nil && bytes.Equal(f.data, data) {
		return nil, nil
	}
	rules, err := ParseRules(data)
	if err != nil {
		return nil, err
	}
	f.data = data
	return &rules, nil
}

func (s *routeSync) start() error {
	opts, o := s.opts, s.o
	rules, err := s.domains.read(opts.DomainPath, false)
	if err != nil {
		return err
	}
	o.ReplaceRules(*rules, time.Now())
	if _, err := os.Stat("/proc/net/if_inet6"); err != nil {
		o.mu.Lock()
		o.noV6 = true
		o.mu.Unlock()
		opts.ExclSet.NoV6 = true
		s.exclusions = opts.ExclSet
	}
	var exclErr error
	if opts.ExcludePath != "" {
		r, e := s.excluded.read(opts.ExcludePath, true)
		exclErr = e
		if e == nil {
			o.ReplaceExclusions(*r, time.Now())
		}
	}
	// Ошибка снимка не мешает заново обучаться по DNS.
	o.mu.Lock()
	_ = o.cache.Load(opts.SnapshotPath, time.Now())
	if opts.ExcludePath != "" {
		_ = o.excl.Load(opts.ExcludeSnapshotPath, time.Now())
	}
	o.mu.Unlock()
	s.maintain(routerAddresses(), nil, nil, true, exclErr)
	s.lastRefresh = time.Now()
	return nil
}

func (s *routeSync) packet(packet []byte, received time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	// Пакет мог ждать обработки дольше TTL. Разбор TCP всё равно нужен:
	// иначе следующий фрагмент потеряет начало сообщения.
	inc, exc := s.o.processAll(packet, received, time.Since(received))
	if len(inc) == 0 && len(exc) == 0 {
		return false
	}
	s.apply(inc, exc)
	if s.pairErr != nil || s.exclErr != nil {
		s.o.setState(false, errors.Join(s.pairErr, s.exclErr))
		return false
	}
	// Не засчитываем отложенную установку метки IPv6.
	now := time.Now()
	for _, ch := range exc {
		if !ch.Expiry.After(now) {
			return false
		}
	}
	for _, ch := range inc {
		if !ch.Expiry.After(now) || !s.marked[markKey{ch.Client, ch.Dest.Is6()}] {
			return false
		}
	}
	return true
}

// Ошибка остаётся до успешного полного восстановления этого набора.
// Обычное добавление следующего адреса не исправляет пропущенное удаление.
func (s *routeSync) apply(inc, exc []Change) {
	if len(exc) > 0 {
		if err := s.exclusions.Apply(exc, time.Now()); err != nil {
			s.exclErr = err
		}
	}
	if len(inc) > 0 {
		if err := s.pairs.apply(inc, time.Now(), s.marked); err != nil {
			s.pairErr = err
		}
	}
}

func (s *routeSync) tick() {
	rules, err := s.domains.read(s.opts.DomainPath, false)
	var exclusions *Rules
	if s.opts.ExcludePath != "" {
		var e error
		exclusions, e = s.excluded.read(s.opts.ExcludePath, true)
		err = errors.Join(err, e)
	}
	s.maintain(routerAddresses(), rules, exclusions, false, err)
	s.audit()
}

// Внешняя проверка работает с уже очищенными от просроченных пар
// счётчиками. Пока выполняются команды, обработка DNS не блокируется.
func (s *routeSync) audit() {
	o := s.o
	o.mu.Lock()
	sizes := maps.Clone(o.cache.setSizes)
	maps.Copy(sizes, o.excl.setSizes)
	o.mu.Unlock()
	refreshDue := time.Since(s.lastRefresh) >= time.Minute
	if len(sizes) == 0 && !refreshDue {
		return
	}
	check := s.pairs.audit(sizes)
	// Сверка количества не видит замену одним другим адресом или изменение
	// таймаута. Раз в минуту обновляем все действующие адреса без flush.
	if refreshDue {
		check.pairs, check.excl = true, true
		s.lastRefresh = time.Now()
	}
	if !check.pairs && !check.excl && len(check.excess) == 0 {
		return
	}

	// Между проверкой и применением мог прийти новый DNS. Только теперь,
	// под тем же замком, что и packet, получаем актуальные адреса и TTL.
	s.mu.Lock()
	defer s.mu.Unlock()
	var inc, exc []Change
	o.mu.Lock()
	if check.pairs && s.pairErr == nil {
		for _, k := range check.missing {
			delete(s.marked, k)
		}
		inc = refresh(o.cache, time.Now())
	}
	if check.excl && s.exclErr == nil {
		exc = refresh(o.excl, time.Now())
	}
	for _, k := range check.excess {
		del := Change{Client: k.client, Dest: k.dest, Delete: true}
		if k.client == networkWide {
			if s.opts.ExcludePath != "" && s.exclErr == nil && o.excl.pairs[k] == nil {
				exc = append(exc, del)
			}
		} else if s.pairErr == nil && o.cache.pairs[k] == nil {
			inc = append(inc, del)
		}
	}
	o.mu.Unlock()
	s.apply(inc, exc)
	if err := errors.Join(s.pairErr, s.exclErr); err != nil {
		o.setState(false, err)
	}
}

// За время чтения таблиц TTL мог истечь. Expire не обходит пары,
// если ближайший срок ещё не наступил.
func refresh(c *Cache, now time.Time) []Change {
	expired := c.Expire(now)
	if len(expired) == 0 {
		return c.allCurrent()
	}
	return append(expired, c.allCurrent()...)
}

func cleanCache(c *Cache, rules *Rules, now time.Time) []Change {
	if rules != nil {
		return c.ReplaceRules(*rules, now)
	}
	return c.Expire(now)
}

func (s *routeSync) maintain(local []netip.Addr, rules, excluded *Rules, initial bool, readErr error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	o := s.o
	var inc []Change
	if local != nil {
		inc = o.SetLocalAddresses(local)
	}
	now := time.Now()
	o.mu.Lock()
	inc = append(cleanCache(o.cache, rules, now), inc...)
	exc := cleanCache(o.excl, excluded, now)
	resetPairs := initial || s.pairErr != nil
	resetExcl := initial || s.exclErr != nil
	if resetPairs {
		inc = o.cache.allCurrent()
	}
	if resetExcl {
		exc = o.excl.allCurrent()
	}
	o.mu.Unlock()
	if resetExcl && s.opts.ExcludePath != "" {
		s.exclErr = s.exclusions.ReplaceAll(exc, time.Now())
		exc = nil
	}
	if resetPairs {
		s.marked = make(marks)
		s.pairErr = s.pairs.replaceAll(inc, time.Now(), s.marked)
		inc = nil
	}
	s.apply(inc, exc)
	err := errors.Join(readErr, s.pairErr, s.exclErr)
	o.setState(err == nil, err)
}

func (s *routeSync) save() error {
	o := s.o
	o.mu.Lock()
	pairs := o.cache.snapshot()
	excl := o.excl.snapshot()
	o.mu.Unlock()
	err := pairs.save(s.opts.SnapshotPath)
	if s.opts.ExcludePath != "" {
		err = errors.Join(err, excl.save(s.opts.ExcludeSnapshotPath))
	}
	return err
}
