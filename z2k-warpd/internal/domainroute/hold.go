package domainroute

import (
	"sync"
	"sync/atomic"
	"time"
)

// Ответ DNS придерживаем, пока его адреса не легли в наборы. Иначе устройство
// успевает открыть соединение раньше, чем адрес попал в набор: захват 14.11 —
// SYN через 3 мс после ответа, адрес в наборе позже, и первое соединение к
// исключению уходило в WARP.
//
// holdMax — дольше ответ не держим, даже если запись в наборы не кончилась.
// Самый долгий путь записи — первое устройство в маршрутизации: ipset create и
// add одним restore (~10 мс), iptables -C и -A (~100 мс каждая; замер на
// роутере Марка 14.11) — около 230 мс. Предел вдвое больше и меньше секунды,
// после которой резолверы устройств повторяют запрос.
//
// holdQueueLen — очередь ядра по умолчанию (1024): столько и разборщику.
const (
	holdMax      = 500 * time.Millisecond
	holdQueueLen = 1024
)

type heldPacket struct {
	packet   []byte
	received time.Time
	release  func()
}

// holder разбирает пакеты по одному, в порядке прихода: обрывки ответа по
// TCP собираются только так. release пакета вызывается ровно один раз — после
// разбора или по holdMax, что раньше.
type holder struct {
	mu       sync.Mutex
	stopping bool
	jobs     chan heldPacket
	done     chan struct{}
	limit    time.Duration
	stats    *dnsCaptureStats
}

func newHolder(handle func([]byte, time.Time) bool, limit time.Duration, queue int, stats *dnsCaptureStats) *holder {
	h := &holder{jobs: make(chan heldPacket, queue), done: make(chan struct{}), limit: limit, stats: stats}
	go func() {
		defer close(h.done)
		for j := range h.jobs {
			if handle(j.packet, j.received) {
				h.stats.recordRouteReady(time.Since(j.received))
			}
			if j.release != nil {
				j.release()
			}
		}
	}()
	return h
}

// push: release == nil — копия пакета (NFLOG), держать нечего.
func (h *holder) push(packet []byte, received time.Time, release func()) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.stopping || len(packet) == 0 {
		if release != nil {
			release()
		}
		return
	}
	h.stats.packets.Add(1)
	if len(h.jobs) == cap(h.jobs) {
		// Разборщик не успевает: ответ отпускаем сразу, без обучения.
		h.stats.queueOverflows.Add(1)
		if release != nil {
			release()
		}
		return
	}
	if release != nil {
		release = releaseOnce(received.Add(h.limit), release, &h.stats.holdTimeouts)
	}
	// Пока держим mu, только разборщик может изменить длину очереди,
	// забрав пакет. Место для отправки уже есть.
	h.jobs <- heldPacket{packet: packet, received: received, release: release}
}

// stop разбирает и отпускает всё принятое; новые пакеты отпускаются сразу.
func (h *holder) stop() {
	h.mu.Lock()
	if !h.stopping {
		h.stopping = true
		close(h.jobs)
	}
	h.mu.Unlock()
	<-h.done
}

func releaseOnce(deadline time.Time, release func(), holdTimeouts *atomic.Uint64) func() {
	var once sync.Once
	t := time.AfterFunc(time.Until(deadline), func() {
		once.Do(func() {
			holdTimeouts.Add(1)
			release()
		})
	})
	return func() {
		t.Stop()
		once.Do(release)
	}
}
