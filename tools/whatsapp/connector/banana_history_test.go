package app

import (
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
	"sync/atomic"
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

func TestBananaHistoryBackfillPreservesCurrentReadState(t *testing.T) {
	a := newTestApp(t)
	a.wa = newFakeWA()
	chat := "123@g.us"
	for _, live := range []int{0, 3} {
		if err := a.db.SetChatUnreadCount(chat, live); err != nil {
			t.Fatal(err)
		}
		page := &events.HistorySync{Data: &waHistorySync.HistorySync{SyncType: waHistorySync.HistorySync_ON_DEMAND.Enum(),
			Conversations: []*waHistorySync.Conversation{{ID: proto.String(chat), UnreadCount: proto.Uint32(uint32(3 - live))}}}}
		a.handleHistorySync(t.Context(), SyncOptions{}, page, new(atomic.Int64), new(atomic.Int64), func(string, string) {})
		got, err := a.db.GetChat(chat)
		if err != nil || got.UnreadCount != live || got.Unread != (live > 0) {
			t.Fatalf("read state changed: %+v %v", got, err)
		}
	}
}
