package domainroute

import (
	"slices"
	"sync"
	"sync/atomic"
	"time"
)

const routeReadyWindow = 1024

type DNSCaptureStatus struct {
	// Пакеты NFQUEUE и NFLOG, включая TCP-фрагменты.
	Packets        uint64 `json:"packets"`
	HoldTimeouts   uint64 `json:"hold_timeouts"`
	QueueOverflows uint64 `json:"queue_overflows"`
	// Перцентили по последним RouteReadySamples успешным измерениям.
	RouteReadySamples int     `json:"route_ready_samples"`
	RouteReadyP50MS   float64 `json:"route_ready_p50_ms"`
	RouteReadyP95MS   float64 `json:"route_ready_p95_ms"`
	RouteReadyP99MS   float64 `json:"route_ready_p99_ms"`
}

type dnsCaptureStats struct {
	packets        atomic.Uint64
	holdTimeouts   atomic.Uint64
	queueOverflows atomic.Uint64

	mu         sync.Mutex
	routeReady [routeReadyWindow]time.Duration
	next       int
	count      int
}

func (s *dnsCaptureStats) recordRouteReady(d time.Duration) {
	s.mu.Lock()
	s.routeReady[s.next] = d
	s.next = (s.next + 1) % len(s.routeReady)
	if s.count < len(s.routeReady) {
		s.count++
	}
	s.mu.Unlock()
}

func (s *dnsCaptureStats) snapshot() DNSCaptureStatus {
	status := DNSCaptureStatus{
		HoldTimeouts:   s.holdTimeouts.Load(),
		QueueOverflows: s.queueOverflows.Load(),
		Packets:        s.packets.Load(),
	}
	var window [routeReadyWindow]time.Duration
	s.mu.Lock()
	samples := window[:s.count]
	copy(samples, s.routeReady[:s.count])
	s.mu.Unlock()
	if len(samples) == 0 {
		return status
	}
	slices.Sort(samples)
	percentileMS := func(p int) float64 {
		// Ранг с округлением вверх, начиная с единицы.
		rank := (p*len(samples) + 99) / 100
		return float64(samples[rank-1]) / float64(time.Millisecond)
	}
	status.RouteReadySamples = len(samples)
	status.RouteReadyP50MS = percentileMS(50)
	status.RouteReadyP95MS = percentileMS(95)
	status.RouteReadyP99MS = percentileMS(99)
	return status
}
