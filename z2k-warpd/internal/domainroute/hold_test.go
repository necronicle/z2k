package domainroute

import (
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// Ответ отпускается после того, как разобран: адрес уже в наборе, когда
// устройство получает ответ и открывает соединение.
func TestHolderReleasesAfterHandlingInOrder(t *testing.T) {
	var mu sync.Mutex
	var events []string
	var stats dnsCaptureStats
	h := newHolder(func(p []byte, _ time.Time) bool {
		mu.Lock()
		events = append(events, "handle "+string(p))
		mu.Unlock()
		return false
	}, time.Minute, 8, &stats)
	done := make(chan struct{}, 2)
	for _, p := range []string{"a", "b"} {
		p := p
		h.push([]byte(p), time.Now(), func() {
			mu.Lock()
			events = append(events, "release "+p)
			mu.Unlock()
			done <- struct{}{}
		})
	}
	<-done
	<-done
	h.stop()
	want := []string{"handle a", "release a", "handle b", "release b"}
	if len(events) != len(want) {
		t.Fatalf("events %v", events)
	}
	for i := range want {
		if events[i] != want[i] {
			t.Fatalf("events %v, want %v", events, want)
		}
	}
}

// Застрявшая запись в наборы не держит DNS дольше предела, и ответ
// отпускается ровно один раз.
func TestHolderReleasesByLimitOnce(t *testing.T) {
	block := make(chan struct{})
	var stats dnsCaptureStats
	h := newHolder(func([]byte, time.Time) bool {
		<-block
		return true
	}, 20*time.Millisecond, 8, &stats)
	var n atomic.Int32
	released := make(chan struct{}, 1)
	start := time.Now()
	h.push([]byte("x"), start, func() { n.Add(1); released <- struct{}{} })
	<-released
	if d := time.Since(start); d > time.Second {
		t.Fatalf("held %v", d)
	}
	close(block)
	h.stop()
	if n.Load() != 1 {
		t.Fatalf("released %d times", n.Load())
	}
	s := stats.snapshot()
	if s.Packets != 1 || s.HoldTimeouts != 1 || s.QueueOverflows != 0 || s.RouteReadySamples != 1 || s.RouteReadyP50MS < 20 {
		t.Fatalf("capture status %+v", s)
	}
}

// Переполнение, остановка и пустой пакет — отпускаем сразу.
func TestHolderReleasesImmediatelyWhenItCannotHold(t *testing.T) {
	block := make(chan struct{})
	started := make(chan struct{}, 1)
	var stats dnsCaptureStats
	h := newHolder(func([]byte, time.Time) bool {
		started <- struct{}{}
		<-block
		return false
	}, time.Minute, 1, &stats)
	var n atomic.Int32
	rel := func() { n.Add(1) }
	h.push([]byte("busy"), time.Now(), func() {}) // разборщик занят этим
	<-started
	h.push([]byte("queued"), time.Now(), func() {})
	h.push([]byte("overflow"), time.Now(), rel)
	h.push(nil, time.Now(), rel)
	if n.Load() != 2 {
		t.Fatalf("overflow/empty released %d of 2", n.Load())
	}
	close(block)
	h.stop()
	h.push([]byte("late"), time.Now(), rel)
	if n.Load() != 3 {
		t.Fatal("packet after stop not released")
	}
	s := stats.snapshot()
	if s.Packets != 3 || s.HoldTimeouts != 0 || s.QueueOverflows != 1 || s.RouteReadySamples != 0 {
		t.Fatalf("capture status %+v", s)
	}
}

func TestHolderCaptureStatsUnderBurst(t *testing.T) {
	started := make(chan struct{})
	block := make(chan struct{})
	var stats dnsCaptureStats
	var processed, released atomic.Int64
	h := newHolder(func(packet []byte, _ time.Time) bool {
		if processed.Add(1) == 1 {
			close(started)
			<-block
		}
		return packet[0] == 'r'
	}, time.Minute, holdQueueLen, &stats)
	release := func() { released.Add(1) }
	h.push([]byte("unrelated"), time.Now(), release)
	<-started
	// Два вида захвата заполняют одну очередь. Время приёма предшествует
	// обработке на две секунды, даже если сам обработчик отработал мгновенно.
	received := time.Now().Add(-2 * time.Second)
	for i := 0; i < holdQueueLen; i++ {
		if i%2 == 0 {
			h.push([]byte("relevant"), received, nil)
		} else {
			h.push([]byte("relevant"), received, release)
		}
	}
	for i := 0; i < 2*holdQueueLen; i++ {
		if i%2 == 0 {
			h.push([]byte("relevant"), time.Now(), nil)
		} else {
			h.push([]byte("relevant"), time.Now(), release)
		}
	}
	if n := released.Load(); n != holdQueueLen {
		t.Errorf("immediately released %d packets, want %d", n, holdQueueLen)
	}
	close(block)
	h.stop()
	if n := processed.Load(); n != holdQueueLen+1 {
		t.Errorf("processed %d packets, want %d", n, holdQueueLen+1)
	}
	if n := released.Load(); n != 1+holdQueueLen/2+holdQueueLen {
		t.Errorf("released %d packets, want %d", n, 1+holdQueueLen/2+holdQueueLen)
	}
	s := stats.snapshot()
	if s.Packets != 3*holdQueueLen+1 || s.HoldTimeouts != 0 || s.QueueOverflows != 2*holdQueueLen || s.RouteReadySamples != holdQueueLen {
		t.Fatalf("capture status %+v", s)
	}
	if s.RouteReadyP50MS < 2000 || s.RouteReadyP95MS < s.RouteReadyP50MS || s.RouteReadyP99MS < s.RouteReadyP95MS {
		t.Fatalf("route-ready percentiles %+v", s)
	}
}

func TestHolderStopWaitsForTimeoutVerdict(t *testing.T) {
	var stats dnsCaptureStats
	var calls atomic.Int32
	handled := make(chan struct{})
	releasing := make(chan struct{})
	finish := make(chan struct{})
	h := newHolder(func([]byte, time.Time) bool {
		<-releasing
		close(handled)
		return false
	}, time.Millisecond, 1, &stats)
	h.push([]byte("relevant"), time.Now(), func() {
		calls.Add(1)
		close(releasing)
		<-finish
	})
	<-handled
	stopped := make(chan struct{})
	go func() {
		h.stop()
		close(stopped)
	}()
	select {
	case <-stopped:
		t.Error("stopped before the timeout verdict finished")
	case <-time.After(20 * time.Millisecond):
	}
	close(finish)
	<-stopped
	if n := calls.Load(); n != 1 || stats.snapshot().HoldTimeouts != 1 {
		t.Fatalf("verdicts %d, capture status %+v", n, stats.snapshot())
	}
}
