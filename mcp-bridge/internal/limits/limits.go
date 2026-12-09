// Package limits holds the bridge's token buckets and fixed-window counters.
package limits

import (
	"sync"
	"time"
)

// Bucket is a token bucket. Allow removes one token.
type Bucket struct {
	mu     sync.Mutex
	tokens float64
	last   time.Time
	burst  float64
	rate   float64
	now    func() time.Time
}

// NewBucket returns a full bucket. rate is tokens added per second.
func NewBucket(burst, rate float64) *Bucket {
	return &Bucket{tokens: burst, last: time.Now(), burst: burst, rate: rate, now: time.Now}
}

// Allow reports whether one token was available.
func (b *Bucket) Allow() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	now := b.now()
	elapsed := now.Sub(b.last).Seconds()
	if elapsed > 0 {
		b.tokens += elapsed * b.rate
		if b.tokens > b.burst {
			b.tokens = b.burst
		}
		b.last = now
	}
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

// Window is a fixed-window counter keyed by a string.
type Window struct {
	mu    sync.Mutex
	limit int
	per   time.Duration
	now   func() time.Time
	m     map[string]*slot
}

type slot struct {
	start time.Time
	n     int
}

// NewWindow returns a counter that allows limit events per window.
func NewWindow(limit int, per time.Duration) *Window {
	return &Window{limit: limit, per: per, now: time.Now, m: map[string]*slot{}}
}

// Allow reports whether key is still under the limit and counts the attempt.
func (w *Window) Allow(key string) bool {
	if w == nil || w.limit <= 0 {
		return false
	}
	now := w.now()
	w.mu.Lock()
	defer w.mu.Unlock()
	if len(w.m) > 4096 {
		for k, slot := range w.m {
			if now.Sub(slot.start) >= w.per {
				delete(w.m, k)
			}
		}
	}
	s := w.m[key]
	if s == nil || now.Sub(s.start) >= w.per {
		w.m[key] = &slot{start: now, n: 1}
		return true
	}
	if s.n >= w.limit {
		return false
	}
	s.n++
	return true
}
