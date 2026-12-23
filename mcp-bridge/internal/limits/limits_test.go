package limits

import (
	"testing"
	"time"
)

func TestBucketBurstThenRefill(t *testing.T) {
	b := NewBucket(2, 1)
	now := time.Now()
	b.now = func() time.Time { return now }
	if !b.Allow() || !b.Allow() || b.Allow() {
		t.Fatal("burst of 2")
	}
	now = now.Add(time.Second)
	if !b.Allow() {
		t.Fatal("expected refill")
	}
	if b.Allow() {
		t.Fatal("refill is one token per second")
	}
}

func TestWindow(t *testing.T) {
	w := NewWindow(2, time.Minute)
	now := time.Now()
	w.now = func() time.Time { return now }
	if !w.Allow("a") || !w.Allow("a") || w.Allow("a") {
		t.Fatal("limit 2")
	}
	if !w.Allow("b") {
		t.Fatal("other key is independent")
	}
	now = now.Add(time.Minute)
	if !w.Allow("a") {
		t.Fatal("window should reset")
	}
}
