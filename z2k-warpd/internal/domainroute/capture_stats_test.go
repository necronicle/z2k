package domainroute

import (
	"testing"
	"time"
)

func TestDNSCaptureStatsRecentPercentiles(t *testing.T) {
	var stats dnsCaptureStats
	if got := stats.snapshot(); got != (DNSCaptureStatus{}) {
		t.Fatalf("empty capture status %+v", got)
	}
	stats.recordRouteReady(500 * time.Microsecond)
	if got := stats.snapshot(); got.RouteReadySamples != 1 || got.RouteReadyP50MS != 0.5 || got.RouteReadyP95MS != 0.5 || got.RouteReadyP99MS != 0.5 {
		t.Fatalf("single sample status %+v", got)
	}
	for i := 0; i < routeReadyWindow; i++ {
		stats.recordRouteReady(2 * time.Second)
	}
	// Перезаписываем окно более быстрыми измерениями в обратном
	// порядке. Значения выше не должны влиять на перцентили.
	for i := routeReadyWindow; i > 0; i-- {
		stats.recordRouteReady(time.Duration(i) * time.Millisecond)
	}
	got := stats.snapshot()
	if got.RouteReadySamples != routeReadyWindow || got.RouteReadyP50MS != 512 || got.RouteReadyP95MS != 973 || got.RouteReadyP99MS != 1014 {
		t.Fatalf("full sample window status %+v", got)
	}
}
