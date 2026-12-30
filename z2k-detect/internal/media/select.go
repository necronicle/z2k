package media

import (
	"context"
	"crypto/tls"
	"sort"
	"time"
)

// TLSVersions applies equally to selection, diagnostics and control loads.
func (t Target) TLSVersions() []uint16 {
	if t.Pool == "yt_tcp" || t.Pool == "gv_tcp" {
		return []uint16{tls.VersionTLS12, tls.VersionTLS13}
	}
	return []uint16{tls.VersionTLS13}
}

// Only TCP video finalists use a fourth, multi-range load. Keep the short
// sweep budget and allow up to four streams plus a locked failure recheck.
const VideoFinalRound = 3

func (t Target) SearchBudget() int {
	const ordinary = 32 << 20
	if t.Kind == "video" && t.Pool == "gv_tcp" {
		return ordinary + 5*videoStream
	}
	return ordinary
}

type Pair struct {
	Strategy int
	Targets  []Target
}
type Attempt struct {
	Strategy int
	IP       string
	Round    int
	Results  []Result
}
type Selection struct {
	Status   string
	Key      string
	Winner   int
	IP       string
	Attempts []Attempt
}
type Measure func(context.Context, Target, int, uint16) Result
type Search struct {
	Locked                bool
	Count, First, Current int
	Groups                [][]Target // each group must pass as a unit (e.g. Instagram site and API)
	Measure               Measure
	Budget                int
	Progress              func(Selection)
}

type candidate struct {
	Pair
	times []time.Duration
}

// Each pair is measured on fresh connections. Never combine a partial
// success on one address with a different address or strategy.
func (s Search) Run(ctx context.Context) Selection {
	out := Selection{Status: "incomplete"}
	if len(s.Groups) == 0 || s.Count < 1 || s.Count > 512 || s.Measure == nil {
		return out
	}
	preview := len(s.Groups[0]) > 0 && s.Groups[0][0].Kind == "preview" && s.Groups[0][0].Pool == "yt_tcp" && s.Groups[0][0].IP.Is4()
	lastRound := 2
	if len(s.Groups[0]) == 1 && s.Groups[0][0].Kind == "video" && s.Groups[0][0].Pool == "gv_tcp" {
		lastRound = VideoFinalRound
	}
	seed := s.First
	if s.Locked {
		if s.Current < 1 || s.Current > s.Count {
			return out
		}
		// Start on the incumbent address before reusing a working preview IP.
		s.First = s.Current
	}
	budget := s.Budget
	missing := false
	missingReason := "unconfirmed"
	unconfirmed := false
	consecutive := 0
	var videoBytes int
	measure := func(p Pair, round int) (time.Duration, bool) {
		a := Attempt{Strategy: p.Strategy, IP: p.Targets[0].IP.String(), Round: round}
		long := round == VideoFinalRound
		if long {
			if budget < videoStream {
				budget = 0
				return 0, false
			}
			// A long request can be in flight for seconds. Show the actual
			// strategy being tested, not the previous short measurement.
			if s.Progress != nil {
				pending := out
				pending.Attempts = append(pending.Attempts, a)
				s.Progress(pending)
			}
		}
		var slow time.Duration
		ok := true
		for _, target := range p.Targets {
			versions := target.TLSVersions()
			if long {
				target.longVideo = true
				versions = []uint16{tls.VersionTLS13}
			}
			if len(versions) == 2 && (round+len(out.Attempts))%2 != 0 {
				versions[0], versions[1] = versions[1], versions[0]
			}
			if target.Kind == "preview" && round == 2 {
				target.URL = "https://i.ytimg.com/vi/9bZkp7q19f0/mqdefault.jpg"
			}
			for _, v := range versions {
				if ctx.Err() != nil || budget <= 0 {
					return 0, false
				}
				r := s.Measure(ctx, target, p.Strategy, v)
				budget -= r.Bytes
				if !long && !(target.Kind == "video" && r.VideoUnavailable()) && (r.Error == "unconfirmed" || r.Error == "bind" || r.Error == "connect") && ctx.Err() == nil && budget > 0 {
					retryBytes := r.Bytes
					r = s.Measure(ctx, target, p.Strategy, v)
					budget -= r.Bytes
					r.Bytes += retryBytes
				}
				a.Results = append(a.Results, r)
				if target.Kind == "video" && r.VideoUnavailable() {
					out.Status = "pending-resource"
					out.Winner, out.IP = 0, ""
					out.Attempts = append(out.Attempts, a)
					return 0, false
				}
				if long && r.Error == "" {
					if r.Count != s.Count || r.Key == "" || r.Duration <= 0 || r.Bytes <= videoPart || r.Bytes > videoStream || (videoBytes > 0 && videoBytes != r.Bytes) {
						out.Status = "unconfirmed"
						out.Attempts = append(out.Attempts, a)
						return 0, false
					}
					videoBytes = r.Bytes
				}
				if r.Error == "unconfirmed" {
					consecutive++
					unconfirmed = true
					if consecutive >= 3 && len(s.Groups) == 1 {
						out.Status = "unconfirmed"
					}
					out.Attempts = append(out.Attempts, a)
					if s.Progress != nil {
						s.Progress(out)
					}
					return 0, false
				}
				if r.Error == "connect" || r.Error == "bind" {
					unconfirmed = true
					consecutive++
					if consecutive >= 3 && len(s.Groups) == 1 {
						out.Status = r.Error
					}
					out.Attempts = append(out.Attempts, a)
					if s.Progress != nil {
						s.Progress(out)
					}
					return 0, false
				}
				consecutive = 0
				if (s.Locked && (r.Key == "" || r.Count != s.Count || (r.Error == "" && r.Duration <= 0))) || r.Error == "setup" || r.Error == "invalid" || (r.Count != 0 && r.Count != s.Count) {
					out.Status = "unconfirmed"
					out.Attempts = append(out.Attempts, a)
					return 0, false
				}
				if r.Key != "" {
					if out.Key == "" {
						out.Key = r.Key
					}
					if r.Key != out.Key {
						out.Status = "key-conflict"
						return 0, false
					}
				}
				if r.Error != "" || r.TLS != tls.VersionName(v) || r.Key == "" {
					ok = false
				}
				if !ok {
					break
				}
				if r.Duration > slow {
					slow = r.Duration
				}
			}
		}
		out.Attempts = append(out.Attempts, a)
		if s.Progress != nil {
			s.Progress(out)
		}
		return slow, ok
	}
	order := []int{}
	if s.First >= 1 && s.First <= s.Count {
		order = append(order, s.First)
	}
	if !preview || seed == s.First || seed < 1 || seed > s.Count {
		seed = 0
	}
	if seed > 0 {
		order = append(order, seed)
	}
	for i := 1; i <= s.Count; i++ {
		if i != s.First && i != seed {
			order = append(order, i)
		}
	}
	var accepted []candidate
	var first []Target
	// One deferred retry for gaps in the first pass. Re-run the whole
	// pair, including both TLS handshakes, without retrying good candidates.
	initial := len(order)
	for pos := 0; pos < len(order); pos++ {
		n := order[pos]
		unconfirmed = false
		groups := s.Groups
		if len(first) > 0 {
			// Once a preview has passed both versions, compare on that IP.
			if preview {
				groups = [][]Target{first}
			} else {
				groups = append([][]Target{first}, groups...)
			}
		}
		for idx, g := range groups {
			if len(g) == 0 {
				return out
			}
			if idx > 0 && len(first) > 0 && g[0].IP == first[0].IP {
				continue
			}
			p := Pair{n, g}
			duration, ok := measure(p, 0)
			if out.Status != "incomplete" || ctx.Err() != nil || budget <= 0 {
				return out
			}
			if ok {
				unconfirmed = false
				if first == nil {
					first = g
				}
				accepted = append(accepted, candidate{p, []time.Duration{duration}})
				break
			}
		}
		if unconfirmed {
			if pos < initial {
				order = append(order, n)
			} else {
				missing = true
				a := out.Attempts[len(out.Attempts)-1]
				if len(a.Results) > 0 {
					missingReason = a.Results[len(a.Results)-1].Error
				}
			}
		}
	}
	if missing {
		out.Status = missingReason
		return out
	}
	sort.SliceStable(accepted, func(i, j int) bool { return accepted[i].times[0] < accepted[j].times[0] })
	if len(accepted) > 3 {
		for _, c := range accepted[3:] {
			if c.Strategy == s.Current {
				accepted[3] = c
				accepted = accepted[:4]
				break
			}
		}
		if len(accepted) > 3 && accepted[3].Strategy != s.Current {
			accepted = accepted[:3]
		}
	}
	for round := 1; round <= lastRound; round++ {
		for i := range accepted {
			c := &accepted[(i+round)%len(accepted)]
			if len(c.times) != round {
				continue
			}
			duration, ok := measure(c.Pair, round)
			if round == VideoFinalRound && unconfirmed && out.Status == "incomplete" {
				out.Status = "unconfirmed"
			}
			if out.Status != "incomplete" || ctx.Err() != nil || budget <= 0 {
				return out
			}
			if ok {
				c.times = append(c.times, duration)
			}
		}
	}
	if unconfirmed {
		out.Status = "unconfirmed"
		return out
	}
	out.Status = "no-confirmed-pair"
	var best, active time.Duration
	var oldIP string
	var winner Pair
	for _, c := range accepted {
		if len(c.times) != lastRound+1 {
			continue
		}
		// For equal-size sequences of ranges, the shortest total time wins.
		// Keep the short median for every other target.
		score := c.times[lastRound]
		if lastRound != VideoFinalRound {
			sort.Slice(c.times, func(i, j int) bool { return c.times[i] < c.times[j] })
			score = c.times[1]
		}
		if c.Strategy == s.Current {
			active = score
			oldIP = c.Targets[0].IP.String()
		}
		if best == 0 || score < best {
			best = score
			winner = c.Pair
			out.Winner = c.Strategy
			out.IP = c.Targets[0].IP.String()
			out.Status = "confirmed"
		}
	}
	if active > 0 && active <= best+best/10 {
		out.Winner = s.Current
		out.IP = oldIP
	}
	if !s.Locked || out.Status != "confirmed" {
		return out
	}
	if preview && out.IP != s.Groups[0][0].IP.String() {
		// A win on another IP must beat the original locked pair, not a
		// failed attempt on the new address. Never infer failure from a missing receipt.
		original := out.Attempts[0]
		if original.Strategy == s.Current && loadFailure(original) {
			out.Status = "incomplete"
			s.Progress = nil
			_, ok := measure(Pair{s.Current, s.Groups[0]}, 0)
			if out.Status != "incomplete" || ctx.Err() != nil || budget <= 0 || unconfirmed {
				return out
			}
			if !ok && loadFailure(out.Attempts[len(out.Attempts)-1]) {
				out.Status = "improved"
				return out
			}
		}
		out.Status, out.Winner, out.IP = "retained", s.Current, ""
		return out
	}
	if out.Winner == s.Current {
		out.Status = "retained"
		return out
	}
	if active > 0 {
		// Both strategies passed the complete comparison on this resource.
		out.Status = "improved"
		return out
	}

	// A missing measurement is not evidence of a worse strategy. Only retry a
	// confirmed load failure, on the same resource and address as before.
	out.Status = "incomplete"
	for _, a := range out.Attempts {
		if a.Strategy != s.Current || a.IP != out.IP || !loadFailure(a) {
			continue
		}
		s.Progress = nil
		_, ok := measure(Pair{s.Current, winner.Targets}, a.Round)
		if out.Status != "incomplete" || ctx.Err() != nil || budget <= 0 || unconfirmed {
			out.Winner, out.IP = 0, ""
			return out
		}
		if !ok && loadFailure(out.Attempts[len(out.Attempts)-1]) {
			out.Status = "improved"
			return out
		}
		break
	}
	out.Status, out.Winner, out.IP = "retained", s.Current, ""
	return out
}

func loadFailure(a Attempt) bool {
	for _, r := range a.Results {
		switch r.Error {
		case "transport", "timeout", "read":
			return true
		}
	}
	return false
}
