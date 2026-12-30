package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/necronicle/z2k/z2k-detect/internal/media"
)

func mediaCmd(ctx context.Context, args []string) {
	f := flag.NewFlagSet("media", flag.ExitOnError)
	kind := f.String("target", "preview", "site, preview, instagram, api, video, fbcdn.net, cdninstagram.com")
	ips := f.String("ips", "", "comma-separated addresses")
	dir := f.String("dir", "/tmp/z2k-media", "trial mailbox")
	n := f.Int("strategy", 0, "single trial, zero for network baseline")
	count := f.Int("count", 0, "search the whole pool")
	locked := f.Bool("locked", false, "require improvement over current strategy")
	current := f.Int("current", 0, "current choice")
	first := f.Int("first", 0, "first choice to try")
	limit := f.Duration("timeout", 3*time.Minute, "elapsed time budget")
	family := f.String("family", "ip4", "ip4 or ip6")
	quicMode := f.Bool("quic", false, "measure HTTP/3 independently")
	summary := f.Bool("summary", false, "print a fixed-field report without resource URLs")
	latency := f.Bool("latency", false, "print slowest control request in milliseconds")
	f.Parse(args)
	if *family != "ip4" && *family != "ip6" {
		fatal("invalid family")
	}
	label := *kind
	if *family == "ip6" {
		label += "-v6"
	}
	if *quicMode {
		label += "-quic"
	}
	ctx, cancel := context.WithTimeout(ctx, *limit)
	defer cancel()
	p := media.Probe{Dir: *dir}
	t := media.Target{Kind: *kind}
	compareVideo := *kind == "video" && *count > 0 && !*quicMode
	switch *kind {
	case "preview":
		t.URL = "https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg"
		t.Pool = "yt_tcp"
	case "site":
		t.URL = "https://www.youtube.com/"
		t.Pool = "yt_tcp"
	case "instagram":
		t.URL = "https://www.instagram.com/"
		t.Pool = "rkn_tcp"
	case "api":
		t.URL = "https://i.instagram.com/api/v1/"
		t.Pool = "rkn_tcp"
	case "video", "cdninstagram.com", "fbcdn.net":
		resource, err := media.Discover(ctx, *kind, *family, compareVideo)
		if err != nil && *count > 0 && ctx.Err() == nil {
			resource, err = media.Discover(ctx, *kind, *family, compareVideo)
		}
		if err != nil {
			if *summary {
				if *count == 0 {
					fatal("resource unavailable")
				}
				fmt.Println("pending-resource - 0 - 0 0 0 0 0")
				return
			}
			fatal("public resource unavailable")
		}
		t.URL = resource
		t.Pool = "gv_tcp"
		if *kind != "video" {
			t.Kind = "photo"
			t.Pool = "rkn_tcp"
		}
	default:
		parts := strings.Split(*kind, ":")
		if len(parts) != 3 || parts[0] != "domain" || (parts[1] != "yt_tcp" && parts[1] != "gv_tcp" && parts[1] != "rkn_tcp" && parts[1] != "quic") || !media.ValidDomain(parts[2]) || *ips != "" || (*quicMode != (parts[1] == "quic")) {
			fatal("invalid domain target")
		}
		t.Kind = "domain"
		t.Pool = parts[1]
		t.URL = "https://" + parts[2] + "/"
	}
	if *quicMode {
		t.Pool = "quic"
	}
	u, err := url.Parse(t.URL)
	if err != nil {
		fatal("invalid resource")
	}
	// Only a definite absence of AAAA is a skip. DNS errors remain visible.
	lookup := func(host string) []netip.Addr {
		ips, e := net.DefaultResolver.LookupNetIP(ctx, *family, host)
		var dns *net.DNSError
		if len(ips) == 0 && *summary && (*count > 0 || *latency) && *family == "ip6" && (e == nil || errors.As(e, &dns) && dns.IsNotFound) {
			if *latency {
				fmt.Println("skip-ipv6")
			} else {
				fmt.Println("skip-ipv6 - 0 - 0 0 0 0 0")
			}
			return nil
		}
		if len(ips) == 0 {
			return []netip.Addr{}
		}
		return ips
	}
	var groups [][]media.Target
	add := func(ip netip.Addr) {
		if t.Kind == "domain" && !media.PublicDomainIP(ip) {
			return
		}
		if !ip.IsValid() || ip.Is4() != (*family == "ip4") || ip.IsPrivate() || !ip.IsGlobalUnicast() {
			return
		}
		for _, g := range groups {
			if g[0].IP == ip {
				return
			}
		}
		t.IP = ip
		groups = append(groups, []media.Target{t})
	}
	if *ips == "" {
		addresses := lookup(u.Hostname())
		if addresses == nil {
			return
		}
		for _, ip := range addresses {
			add(ip)
		}
	} else {
		for _, x := range strings.Split(*ips, ",") {
			ip, e := netip.ParseAddr(x)
			if e == nil {
				add(ip)
			}
		}
	}
	if len(groups) == 0 {
		if *summary && *count > 0 {
			fmt.Println("no-address - 0 - 0 0 0 0 0")
			return
		}
		fatal("no address")
	}
	if *kind != "preview" || *quicMode || *family == "ip6" {
		groups = groups[:1]
	}
	if *kind == "instagram" {
		ids := lookup("i.instagram.com")
		if ids == nil {
			return
		}
		if len(ids) == 0 {
			if *summary && *count > 0 {
				fmt.Println("no-mobile-address - 0 - 0 0 0 0 0")
				return
			}
			fatal("missing Instagram API address")
		}
		for i := range groups {
			groups[i] = append(groups[i], media.Target{Kind: "mobile", Pool: t.Pool, URL: "https://i.instagram.com/robots.txt", IP: ids[0]})
		}
	}
	enc := json.NewEncoder(os.Stdout)
	var renew func() (media.Target, error)
	if t.Kind == "video" && *ips == "" {
		renew = func() (media.Target, error) {
			if *summary && *count > 0 {
				if _, err := os.Stat(filepath.Join(*dir, "stop")); err == nil {
					cancel()
					return media.Target{}, media.ErrResource
				}
			}
			fmt.Fprintln(os.Stderr, "Googlevideo · обновляем ссылку на контрольный фрагмент")
			link, e := media.Discover(ctx, "video", *family, compareVideo)
			if e != nil {
				return media.Target{}, e
			}
			u, e := url.Parse(link)
			if e != nil {
				return media.Target{}, media.ErrResource
			}
			addresses, e := net.DefaultResolver.LookupNetIP(ctx, *family, u.Hostname())
			if e == nil {
				for _, ip := range addresses {
					if media.PublicDomainIP(ip) && ip.Is4() == (*family == "ip4") {
						return media.Target{URL: link, IP: ip, Kind: "video", Pool: t.Pool}, nil
					}
				}
			}
			return media.Target{}, media.ErrResource
		}
	}
	if *count == 0 {
		results := controlResults(ctx, groups[0], p.Measure, *n, renew)
		failedLoad := false
		failure := ""
		var slow time.Duration
		for i, r := range results {
			if r.Duration > slow {
				slow = r.Duration
			}
			if r.Error != "" {
				failure = fmt.Sprintf("%s/%s/%d", groups[0][i%len(groups[0])].Kind, r.Error, r.Status)
				switch r.Error {
				case "connect", "transport", "timeout", "read":
					failedLoad = true
				}
			}
			if !*summary {
				enc.Encode(r)
			}
		}
		if *summary && failure != "" {
			if *latency && failedLoad {
				fmt.Println("failed")
				return
			}
			fatal("control failed %s", failure)
		}
		if *summary && *latency {
			fmt.Println(slow.Milliseconds())
		}
		return
	}
	search := media.Search{Count: *count, First: *first, Current: *current, Locked: *locked, Measure: p.Measure, Budget: t.SearchBudget(), Groups: groups}
	if !*summary {
		enc.Encode(runSearch(ctx, search, renew))
		return
	}
	if t.Kind == "video" && t.Pool == "gv_tcp" {
		go watchMediaStop(ctx, cancel, *dir)
	}
	path := filepath.Join(*dir, "progress")
	seen := make(map[int]bool)
	console := os.Getenv("Z2K_MEDIA_CONSOLE") == "1"
	search.Progress = func(s media.Selection) {
		a := s.Attempts[len(s.Attempts)-1]
		seen[a.Strategy] = true
		text := fmt.Sprintf("%s %d %d %d %d %d\n", label, a.Strategy, *count, a.Round, len(s.Attempts), len(seen))
		if console {
			if a.Round == media.VideoFinalRound {
				fmt.Fprintf(os.Stderr, "\rВидео · длинная загрузка · стратегия №%d             ", a.Strategy)
			} else if a.Round > 0 {
				fmt.Fprintf(os.Stderr, "\rФиналисты · повтор %d/2 · стратегия №%d          ", a.Round, a.Strategy)
			} else {
				width := len(seen) * 16 / *count
				fmt.Fprintf(os.Stderr, "\r[%s%s] %d/%d · стратегия №%d    ", strings.Repeat("=", width), strings.Repeat(" ", 16-width), len(seen), *count, a.Strategy)
			}
		}
		if os.WriteFile(path+".new", []byte(text), 0600) == nil {
			os.Rename(path+".new", path)
		}
		if _, err := os.Stat(filepath.Join(*dir, "stop")); err == nil {
			cancel()
		}
	}
	result := runSearch(ctx, search, renew)
	if console {
		fmt.Fprintln(os.Stderr)
	}
	var bytes, passed int
	ms, rate := winnerMetrics(result)
	failures := map[string]int{}
	for _, a := range result.Attempts {
		ok := len(a.Results) > 0
		for i, r := range a.Results {
			bytes += r.Bytes
			if r.Error != "" {
				reason := r.Error
				if r.Cause != "" {
					reason += "+" + r.Cause
				}
				if r.Status != 0 {
					reason += fmt.Sprint("-", r.Status)
				}
				if *kind == "instagram" && i == 1 {
					reason = "mobile/" + reason
				}
				failures[strings.TrimPrefix(r.Requested, "TLS ")+"/"+reason]++
				ok = false
			}
		}
		if ok {
			passed++
		}
	}
	key, ip := result.Key, result.IP
	if key == "" {
		key = "-"
	}
	if ip == "" {
		ip = "-"
	}
	fmt.Print(result.Status, " ", key, " ", result.Winner, " ", ip, " ", len(result.Attempts), " ", passed, " ", bytes, " ", ms, " ", rate)
	if result.Status != "improved" && result.Status != "confirmed" && result.Status != "retained" && len(failures) > 0 {
		var details []string
		for reason, n := range failures {
			details = append(details, fmt.Sprintf("%s=%d", reason, n))
		}
		sort.Strings(details)
		fmt.Print(" ", strings.Join(details, ","))
	}
	fmt.Println()
}

// The shell job compares short nightly checks with ms. A long winner
// supplies only the throughput, never the baseline for a 64 KiB request.
func winnerMetrics(result media.Selection) (ms, rate int) {
	var streamRate int
	for _, a := range result.Attempts {
		if a.Strategy != result.Winner || a.IP != result.IP {
			continue
		}
		for _, r := range a.Results {
			if r.Error != "" || r.Duration <= 0 {
				continue
			}
			elapsed := max(1, int(r.Duration.Milliseconds()))
			speed := int(int64(r.Bytes) * 1000 / 1024 / int64(elapsed))
			if a.Round == media.VideoFinalRound {
				streamRate = speed
			} else if elapsed > ms {
				ms, rate = elapsed, speed
			}
		}
	}
	if streamRate > 0 {
		rate = streamRate
	}
	return ms, rate
}

// A stop request should interrupt a long read, even if no data arrives.
func watchMediaStop(ctx context.Context, cancel context.CancelFunc, dir string) {
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if _, err := os.Stat(filepath.Join(dir, "stop")); err == nil {
				cancel()
				return
			}
		}
	}
}

// One deadline and one byte budget for all attempts, including discarded
// rounds. Only the final sweep contributes to the actual ranking.
func runSearch(ctx context.Context, s media.Search, renew func() (media.Target, error)) media.Selection {
	if renew == nil {
		return s.Run(ctx)
	}
	remaining := s.Budget
	measure := s.Measure
	s.Measure = func(c context.Context, t media.Target, n int, v uint16) media.Result {
		r := measure(c, t, n, v)
		remaining -= r.Bytes
		return r
	}
	for retry := 0; ; retry++ {
		s.Budget = remaining
		result := s.Run(ctx)
		if result.Status != "pending-resource" || retry >= 2 || ctx.Err() != nil || remaining <= 0 {
			return result
		}
		fresh, err := renew()
		if err != nil || ctx.Err() != nil {
			return result
		}
		s.Groups = [][]media.Target{{fresh}}
	}
}

// Restart both TLS versions on the same link, even if only the second
// request was redirected. A repeated redirect remains a resource error.
func controlResults(ctx context.Context, group []media.Target, measure media.Measure, n int, renew func() (media.Target, error)) []media.Result {
restart:
	for retry := 0; ; retry++ {
		var results []media.Result
		for _, v := range group[0].TLSVersions() {
			for _, item := range group {
				r := measure(ctx, item, n, v)
				if item.Kind == "video" && r.VideoUnavailable() {
					r.Error = "pending-resource"
					if renew == nil || retry >= 2 || ctx.Err() != nil {
						return []media.Result{r}
					}
					fresh, err := renew()
					if err != nil || ctx.Err() != nil {
						return []media.Result{r}
					}
					group = []media.Target{fresh}
					continue restart
				}
				results = append(results, r)
			}
		}
		return results
	}
}
