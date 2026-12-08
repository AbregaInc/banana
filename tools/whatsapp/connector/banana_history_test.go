package app

import (
	"testing"
	"time"
)

func TestBananaHistoryRetryReflectsObservedCoverage(t *testing.T) {
	for _, v := range []struct {
		received, advanced, complete bool
		result                       string
		delay                        time.Duration
	}{{false, false, false, "unanswered", 12 * time.Hour}, {true, false, false, "unchanged", 7 * 24 * time.Hour}, {true, true, false, "advanced", time.Minute}, {true, true, true, "primary_complete", 30 * 24 * time.Hour}} {
		start := time.Now()
		p := bananaHistoryDelay(v.received, v.advanced, v.complete)
		if p.Result != v.result || p.Next.Before(start.Add(v.delay)) || p.Next.After(time.Now().Add(v.delay)) {
			t.Fatal(p)
		}
	}
}
