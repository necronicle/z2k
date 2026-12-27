package domainroute

import (
	"bytes"
	"errors"
	"fmt"
	"net/netip"
	"os/exec"
	"strings"
	"time"
)

// Наборы адресов доменов на устройство: IPv4 — z2kd_<IPv4 устройства>, IPv6 —
// z2kd6_<IPv4 устройства>. Устройство в обоих случаях названо своим IPv4: по
// нему спрашивающий сопоставляется и для ответов по IPv6 (таблица соседей).
const (
	clientSetPrefix  = "z2kd_"
	clientSet6Prefix = "z2kd6_"
)

// PairSet uses one supported hash:ip set per LAN client and address family.
// Keenetic's userspace advertises hash:net,net, but its 4.9 kernel lacks that
// set type.
type PairSet struct {
	Binary, IPTablesBinary, IP6TablesBinary string
	// MACOf — MAC устройства по его IPv4. IPv6-трафик устройства метится по
	// MAC: временные IPv6-адреса меняются, MAC — нет. Нет MAC — правило IPv6
	// не ставится до следующего прохода таймера.
	MACOf func(client netip.Addr) (string, bool)
}

// markKey — правило метки устройства в одном семействе.
type markKey struct {
	client netip.Addr
	v6     bool
}

// marks — правила, уже проверенные в этой жизни наблюдателя (см. apply).
type marks map[markKey]bool

// errMarkLater — правило IPv6 пока не поставить: MAC устройства неизвестен
// или цепочки Z2K_WARP в ip6tables ещё нет (скрипт заводит её, когда
// включает IPv6). Не ошибка: следующий проход таймера попробует снова.
var errMarkLater = errors.New("IPv6 mark deferred")

func (s PairSet) ipset(args ...string) ([]byte, error) {
	bin := s.Binary
	if bin == "" {
		bin = "ipset"
	}
	return exec.Command(bin, args...).CombinedOutput()
}

// restore пишет строки одним запуском ipset: запуск на роутере ~10 мс, и
// ответ DNS ждёт записи, а при очистке могут исчезнуть сотни пар сразу.
func (s PairSet) restore(lines []string) ([]byte, error) {
	bin := s.Binary
	if bin == "" {
		bin = "ipset"
	}
	cmd := exec.Command(bin, "restore", "-exist")
	cmd.Stdin = strings.NewReader(strings.Join(lines, "\n") + "\n")
	return cmd.CombinedOutput()
}

func missingSet(output []byte) bool {
	return bytes.HasSuffix(bytes.TrimSpace(output), []byte("The set with the given name does not exist"))
}

// -exist пропускает отсутствующие адреса, но отсутствующий набор
// прерывает restore. Часть строк могла уже выполниться. Повторяем весь
// пакет без удалений из исчезнувших наборов, сохраняя порядок команд.
func (s PairSet) restoreChanges(lines []string) error {
	for len(lines) > 0 {
		out, err := s.restore(lines)
		if err == nil {
			return nil
		}
		restoreErr := fmt.Errorf("ipset restore: %w: %s", err, out)
		if !missingSet(out) {
			return restoreErr
		}
		current, err := s.ipset("list", "-n")
		if err != nil {
			return fmt.Errorf("list ipsets after failed restore (%w): %w: %s", restoreErr, err, current)
		}
		present := make(map[string]bool)
		for _, name := range strings.Fields(string(current)) {
			present[name] = true
		}
		remaining := lines[:0]
		for _, line := range lines {
			command, args, _ := strings.Cut(line, " ")
			name, _, _ := strings.Cut(args, " ")
			if command == "create" {
				present[name] = true
			}
			if command != "del" || present[name] {
				remaining = append(remaining, line)
			}
		}
		if len(remaining) == len(lines) {
			return restoreErr
		}
		lines = remaining
	}
	return nil
}

func (s PairSet) iptables(args ...string) ([]byte, error) {
	bin := s.IPTablesBinary
	if bin == "" {
		bin = "iptables"
	}
	return exec.Command(bin, args...).CombinedOutput()
}
func (s PairSet) ip6tables(args ...string) ([]byte, error) {
	bin := s.IP6TablesBinary
	if bin == "" {
		bin = "ip6tables"
	}
	return exec.Command(bin, args...).CombinedOutput()
}
func clientSet(client netip.Addr) (string, error) {
	if !client.Is4() || !(client.IsPrivate() || carrierNAT.Contains(client)) {
		return "", errors.New("not a LAN client")
	}
	return clientSetPrefix + client.String(), nil
}

// pairSetName — набор пары по семейству адреса назначения.
func pairSetName(client netip.Addr, v6 bool) string {
	if v6 {
		return clientSet6Prefix + client.String()
	}
	return clientSetPrefix + client.String()
}

// setClient — устройство и семейство по имени набора; только канонические
// имена: чужие наборы с похожим префиксом не трогаем.
func setClient(name string) (netip.Addr, bool, bool) {
	prefix, v6 := clientSetPrefix, false
	if strings.HasPrefix(name, clientSet6Prefix) {
		prefix, v6 = clientSet6Prefix, true
	} else if !strings.HasPrefix(name, clientSetPrefix) {
		return netip.Addr{}, false, false
	}
	ip, err := netip.ParseAddr(strings.TrimPrefix(name, prefix))
	if err != nil {
		return netip.Addr{}, false, false
	}
	if _, ce := clientSet(ip); ce != nil || pairSetName(ip, v6) != name {
		return netip.Addr{}, false, false
	}
	return ip, v6, true
}
func markArgs(action string, client netip.Addr, name string) []string {
	return []string{"-w", "-t", "mangle", action, "PREROUTING", "-s", client.String() + "/32", "-m", "set", "--match-set", name, "dst", "-j", "Z2K_WARP"}
}
func mark6Args(action, mac, name string) []string {
	return []string{"-w", "-t", "mangle", action, "PREROUTING", "-m", "mac", "--mac-source", mac, "-m", "set", "--match-set", name, "dst", "-j", "Z2K_WARP"}
}
func (s PairSet) ensureMark(client netip.Addr, name string) error {
	if _, err := s.iptables(markArgs("-C", client, name)...); err == nil {
		return nil
	}
	if out, err := s.iptables(markArgs("-A", client, name)...); err != nil {
		return fmt.Errorf("add WARP DNS mark: %w: %s", err, out)
	}
	return nil
}

// ensureMark6 — правило IPv6 устройства по его текущему MAC. Правило со
// старым MAC (адрес перешёл к другому устройству) снимается.
func (s PairSet) ensureMark6(client netip.Addr) error {
	if s.MACOf == nil {
		return errMarkLater
	}
	mac, ok := s.MACOf(client)
	if !ok {
		return errMarkLater
	}
	name := pairSetName(client, true)
	if _, err := s.ip6tables(mark6Args("-C", mac, name)...); err == nil {
		return nil
	}
	s.removeMark6(name)
	if out, err := s.ip6tables(mark6Args("-A", mac, name)...); err != nil {
		if strings.Contains(string(out), "No chain") {
			return errMarkLater
		}
		return fmt.Errorf("add WARP DNS mark6: %w: %s", err, out)
	}
	return nil
}
func (s PairSet) removeMark(client netip.Addr, name string) {
	// Remove both generations before destroying the set. An upgrade can start
	// the observer before shell selfheal has removed the old direct marks.
	for _, target := range [][]string{{"Z2K_WARP"}, {"MARK", "--set-xmark", "0x989/0x989"}} {
		args := markArgs("-D", client, name)
		args = append(args[:len(args)-1], target...)
		_, _ = s.iptables(args...)
		for i := 0; i < 8; i++ {
			args[3] = "-C"
			if _, err := s.iptables(args...); err != nil {
				break
			}
			args[3] = "-D"
			if _, err := s.iptables(args...); err != nil {
				break
			}
		}
	}
}

// removeMark6 снимает все правила набора, с каким бы MAC они ни стояли.
func (s PairSet) removeMark6(name string) {
	out, err := s.ip6tables("-w", "-t", "mangle", "-S", "PREROUTING")
	if err != nil {
		return
	}
	for _, line := range strings.Split(string(out), "\n") {
		f := strings.Fields(line)
		if len(f) < 2 || f[0] != "-A" || !strings.Contains(" "+line+" ", " --match-set "+name+" dst ") {
			continue
		}
		f[0] = "-D"
		_, _ = s.ip6tables(append([]string{"-w", "-t", "mangle"}, f...)...)
	}
}
func (s PairSet) Apply(changes []Change, now time.Time) error {
	return s.apply(changes, now, make(marks))
}

// apply: marked — правила метки, уже проверенные. Apply проверяет каждое
// устройство пачки; ответ DNS, который ждёт клиент, передаёт общую память на
// всё время наблюдателя: проверка — запуск iptables, ~100 мс. Правило, снятое
// пересборкой файрвола, вернёт ближайший проход таймера через Apply.
func (s PairSet) apply(changes []Change, now time.Time, marked marks) error {
	var lines []string
	var touched []markKey
	added := make(map[markKey]bool)
	deleted := make(map[markKey]bool)
	for _, ch := range changes {
		if _, err := clientSet(ch.Client); err != nil || !EligibleDestination(ch.Dest) {
			return errors.New("invalid WARP DNS pair")
		}
		v6 := ch.Dest.Is6()
		name, key := pairSetName(ch.Client, v6), markKey{ch.Client, v6}
		if !added[key] && !deleted[key] {
			touched = append(touched, key)
		}
		if ch.Delete || !ch.Expiry.After(now) {
			lines = append(lines, fmt.Sprintf("del %s %s -exist", name, ch.Dest))
			deleted[key] = true
			continue
		}
		if !added[key] {
			lines = append(lines, setCreate(name, v6))
			added[key] = true
		}
		lines = append(lines, fmt.Sprintf("add %s %s timeout %d -exist", name, ch.Dest, timeoutSeconds(ch.Expiry, now)))
	}
	if err := s.restoreChanges(lines); err != nil {
		return fmt.Errorf("apply WARP DNS addresses: %w", err)
	}
	for _, key := range touched {
		name := pairSetName(key.client, key.v6)
		if deleted[key] {
			removed, err := s.pruneEmptySet(key, name)
			if removed {
				delete(marked, key)
			}
			if err != nil {
				return err
			}
			if removed {
				continue
			}
		}
		if !added[key] || marked[key] {
			continue
		}
		var err error
		if key.v6 {
			err = s.ensureMark6(key.client)
		} else {
			err = s.ensureMark(key.client, name)
		}
		if errors.Is(err, errMarkLater) {
			continue
		}
		if err != nil {
			return err
		}
		marked[key] = true
	}
	return nil
}

func (s PairSet) pruneEmptySet(key markKey, name string) (bool, error) {
	saved, err := s.ipset("save", name)
	if err != nil {
		if missingSet(saved) {
			return true, nil
		}
		return false, fmt.Errorf("save WARP DNS set %s: %w: %s", name, err, saved)
	}
	if bytes.HasPrefix(saved, []byte("add ")) || bytes.Contains(saved, []byte("\nadd ")) {
		return false, nil
	}
	if key.v6 {
		s.removeMark6(name)
	} else {
		s.removeMark(key.client, name)
	}
	return true, s.destroySet(name)
}

func (s PairSet) destroySet(name string) error {
	if out, err := s.ipset("destroy", name); err != nil && !missingSet(out) {
		return fmt.Errorf("destroy WARP DNS set %s: %w: %s", name, err, out)
	}
	return nil
}

func (s PairSet) ReplaceAll(changes []Change, now time.Time) error {
	return s.replaceAll(changes, now, make(marks))
}

func (s PairSet) replaceAll(changes []Change, now time.Time, marked marks) error {
	started := time.Now()
	output, err := s.ipset("list", "-n")
	if err != nil {
		return fmt.Errorf("list WARP DNS sets: %w: %s", err, output)
	}
	for _, name := range strings.Fields(string(output)) {
		client, v6, ok := setClient(name)
		if !ok {
			continue
		}
		if v6 {
			s.removeMark6(name)
		} else {
			s.removeMark(client, name)
		}
		delete(marked, markKey{client, v6})
		if err := s.destroySet(name); err != nil {
			return err
		}
	}
	return s.apply(changes, now.Add(time.Since(started)), marked)
}

// timeoutSeconds — остаток жизни записи для ipset: вверх до целой секунды,
// в пределах 1..3600 (таймаут набора).
func timeoutSeconds(expiry, now time.Time) int {
	seconds := int(expiry.Sub(now).Seconds())
	if expiry.After(now.Add(time.Duration(seconds) * time.Second)) {
		seconds++
	}
	if seconds < 1 {
		seconds = 1
	}
	if seconds > 3600 {
		seconds = 3600
	}
	return seconds
}

// ExclSetName / ExclSet6Name — наборы адресов доменов-исключений. Совпадение с
// ними проверяют постоянные правила цепочки Z2K_WARP (files/z2k-warp.sh) в
// iptables и ip6tables, поэтому здесь нет правил на клиента; параметры
// создания обязаны совпадать с warp_excl_sets_ensure, иначе -exist откажет
// одному из двух.
const (
	ExclSetName  = "z2k_warp_xdns"
	ExclSet6Name = "z2k_warp_xdns6"
)

// ExclSet пишет адреса доменов-исключений в общие наборы, по семейству.
// NoV6 — ядро без IPv6: набора IPv6 нет и не будет.
type ExclSet struct {
	Binary string
	NoV6   bool
}

func (s ExclSet) ipset(args ...string) ([]byte, error) {
	return PairSet{Binary: s.Binary}.ipset(args...)
}

func setCreate(name string, v6 bool) string {
	family := "inet"
	if v6 {
		family = "inet6"
	}
	return fmt.Sprintf("create %s hash:ip family %s timeout 3600 maxelem 8192 -exist", name, family)
}

func (s ExclSet) Apply(changes []Change, now time.Time) error {
	var lines []string
	created := make(map[string]bool)
	for _, ch := range changes {
		if !EligibleDestination(ch.Dest) {
			return errors.New("invalid WARP exclusion address")
		}
		v6 := ch.Dest.Is6()
		name := ExclSetName
		if v6 {
			name = ExclSet6Name
		}
		if ch.Delete || !ch.Expiry.After(now) {
			lines = append(lines, fmt.Sprintf("del %s %s -exist", name, ch.Dest))
			continue
		}
		if !created[name] {
			lines = append(lines, setCreate(name, v6))
			created[name] = true
		}
		lines = append(lines, fmt.Sprintf("add %s %s timeout %d -exist", name, ch.Dest, timeoutSeconds(ch.Expiry, now)))
	}
	if err := (PairSet{Binary: s.Binary}).restoreChanges(lines); err != nil {
		return fmt.Errorf("apply WARP exclusion addresses: %w", err)
	}
	return nil
}

// ReplaceAll — наборы целиком из кэша: после рестарта демона в них не должно
// остаться адресов доменов, которые человек уже убрал из исключений.
func (s ExclSet) ReplaceAll(changes []Change, now time.Time) error {
	started := time.Now()
	sets := []string{ExclSetName, ExclSet6Name}
	if s.NoV6 {
		sets = sets[:1]
	}
	for _, name := range sets {
		if out, err := (PairSet{Binary: s.Binary}).restore([]string{setCreate(name, name == ExclSet6Name)}); err != nil {
			return fmt.Errorf("create WARP exclusion set: %w: %s", err, out)
		}
		if out, err := s.ipset("flush", name); err != nil {
			return fmt.Errorf("flush WARP exclusion set: %w: %s", err, out)
		}
	}
	return s.Apply(changes, now.Add(time.Since(started)))
}
