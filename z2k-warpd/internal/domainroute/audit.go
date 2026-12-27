package domainroute

import (
	"net/netip"
	"strconv"
	"strings"
)

// Обычный обход проверяет размеры наборов и входы в Z2K_WARP. Полный
// сброс нужен только при старте или после ошибки применения. После
// очистки NDM достаточно вернуть пропавшие правила и адреса.
type repair struct {
	pairs, excl bool
	missing     []markKey
	excess      []pair
}

func setName(k markKey) string {
	if k.client != networkWide {
		return pairSetName(k.client, k.v6)
	}
	if k.v6 {
		return ExclSet6Name
	}
	return ExclSetName
}

// -terse не выгружает адреса других служб роутера. Если версия ipset не
// поддерживает такой вывод, остаётся обычная сверка через restore -exist.
func (s PairSet) audit(sizes map[markKey]int) repair {
	var r repair
	out, err := s.ipset("list", "-terse")
	counts := make(map[string]int, len(sizes))
	if err == nil {
		var name string
		for line := range strings.Lines(string(out)) {
			if n, ok := strings.CutPrefix(line, "Name: "); ok {
				name = strings.TrimSpace(n)
			} else if value, ok := strings.CutPrefix(line, "Number of entries: "); ok {
				if n, e := strconv.Atoi(strings.TrimSpace(value)); e == nil {
					counts[name] = n
				}
			}
		}
	}
	// Детально читаем только переполненные собственные наборы. Пока идёт
	// чтение, кэш может измениться. Удалять разрешено лишь после повторной
	// проверки под замком записи.
	for name, n := range counts {
		var k markKey
		switch name {
		case ExclSetName, ExclSet6Name:
			k = markKey{networkWide, name == ExclSet6Name}
		default:
			client, v6, ok := setClient(name)
			if !ok {
				continue
			}
			k = markKey{client, v6}
		}
		if n <= sizes[k] {
			continue
		}
		data, e := s.ipset("save", name)
		if e != nil {
			continue
		}
		for line := range strings.Lines(string(data)) {
			fields := strings.Fields(line)
			if len(fields) < 3 || fields[0] != "add" || fields[1] != name {
				continue
			}
			ip, e := netip.ParseAddr(fields[2])
			if e == nil && ip.Is6() == k.v6 && EligibleDestination(ip) {
				r.excess = append(r.excess, pair{k.client, ip})
			}
		}
	}
	var v4, v6 map[string]bool
	for k, n := range sizes {
		name := setName(k)
		if k.client == networkWide {
			if counts[name] != n {
				r.excl = true
			}
			continue
		}
		if counts[name] != n {
			r.pairs = true
		}
		var present bool
		if k.v6 {
			if s.MACOf == nil {
				continue
			}
			mac, ok := s.MACOf(k.client)
			if !ok {
				continue
			}
			if v6 == nil {
				v6 = markSnapshot(s.ip6tables)
			}
			present = v6[markLine(mark6Args("-A", mac, name))]
		} else {
			if v4 == nil {
				v4 = markSnapshot(s.iptables)
			}
			present = v4[markLine(markArgs("-A", k.client, name))]
		}
		if !present {
			r.missing = append(r.missing, k)
			r.pairs = true
		}
	}
	return r
}

func markLine(args []string) string {
	// Пропускаем -w -t mangle. ip6tables -S печатает MAC в верхнем регистре.
	return normalizedMark(strings.Join(args[3:], " "))
}

func normalizedMark(line string) string {
	// Название набора и цепочки чувствительны к регистру, MAC — нет.
	prefix, rest, ok := strings.Cut(line, " --mac-source ")
	if !ok {
		return line
	}
	mac, tail, _ := strings.Cut(rest, " ")
	return prefix + " --mac-source " + strings.ToLower(mac) + " " + tail
}

func markSnapshot(run func(...string) ([]byte, error)) map[string]bool {
	lines := make(map[string]bool)
	data, err := run("-w", "-t", "mangle", "-S", "PREROUTING")
	if err == nil {
		for line := range strings.Lines(string(data)) {
			if strings.Contains(line, "-j Z2K_WARP") {
				lines[normalizedMark(strings.TrimSpace(line))] = true
			}
		}
	}
	return lines
}
