package app

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
)

type bananaHistoryProgress struct {
	Next             time.Time
	Result           string
	GapNext          time.Time
	GapStamp, GapRow int64
	GapResult        string
}

func bananaHistoryDelay(received, older, complete bool) bananaHistoryProgress {
	delay, result := 12*time.Hour, "unanswered"
	switch {
	case complete:
		delay, result = 30*24*time.Hour, "primary_complete"
	case older:
		delay, result = time.Minute, "advanced"
	case received:
		delay, result = 7*24*time.Hour, "unchanged"
	}
	return bananaHistoryProgress{Next: time.Now().Add(delay), Result: result}
}

func bananaWait(ctx context.Context, duration time.Duration) bool {
	timer := time.NewTimer(duration)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}

func (a *App) bananaHistory(ctx context.Context, responses <-chan *events.HistorySync) {
	file := filepath.Join(a.StoreDir(), "banana-phone-coverage.json")
	state := map[string]bananaHistoryProgress{}
	if b, err := os.ReadFile(file); err == nil {
		_ = json.Unmarshal(b, &state)
	}
	if state == nil {
		state = map[string]bananaHistoryProgress{}
	}
	for bananaWait(ctx, 5*time.Second) {
		if !a.wa.IsConnected() {
			continue
		}
		chats, err := a.db.ListChats("", 1000000)
		if err != nil {
			if !bananaWait(ctx, time.Minute) {
				return
			}
			continue
		}
		tried, misses := false, 0
		for _, chat := range chats {
			if ctx.Err() != nil {
				return
			}
			prior := state[chat.JID]
			oldestDue := !time.Now().Before(prior.Next)
			gapDue := !time.Now().Before(prior.GapNext)
			if (chat.Kind != "dm" && chat.Kind != "group") || (!oldestDue && !gapDue) {
				continue
			}
			if !a.wa.IsConnected() {
				break
			}
			jid, err := types.ParseJID(chat.JID)
			if err != nil {
				continue
			}
			anchor, err := a.db.GetOldestMessageInfo(chat.JID)
			if err != nil {
				continue
			}
			gap := false
			var stamp, row int64
			if !oldestDue && gapDue {
				var message string
				stamp, row, message, err = a.db.BananaGapAfter(chat.JID, prior.GapStamp, prior.GapRow)
				if err == nil {
					anchor, err = a.db.GetNextMessageInfo(chat.JID, message)
				}
				if err != nil {
					prior.GapNext = time.Now().Add(24 * time.Hour)
					prior.GapStamp, prior.GapRow = 0, 0
					state[chat.JID] = prior
					continue
				}
				gap = true
			}
			tried = true
			identities := []types.JID{a.wa.ResolvePNToLID(ctx, jid)}
			if pn := a.wa.ResolveLIDToPN(ctx, identities[0]); pn != identities[0] {
				identities = append(identities, pn)
			}
			received, complete := false, false
			for _, peer := range identities {
				info := types.MessageInfo{MessageSource: types.MessageSource{Chat: peer, IsFromMe: anchor.FromMe}, ID: anchor.MsgID, Timestamp: anchor.Timestamp}
				if _, err := a.wa.RequestHistorySyncOnDemand(ctx, info, MaxBackfillCount); err != nil {
					break
				}
				timer := time.NewTimer(25 * time.Second)
			awaiting:
				for {
					select {
					case <-ctx.Done():
						timer.Stop()
						return
					case <-timer.C:
						break awaiting
					case response := <-responses:
						for _, c := range response.Data.GetConversations() {
							if a.canonicalStoreJIDString(ctx, c.GetID()) != a.canonicalStoreJID(ctx, jid).String() {
								continue
							}
							received = true
							complete = c.GetEndOfHistoryTransferType() == waHistorySync.Conversation_COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY
							break awaiting
						}
					}
				}
				timer.Stop()
				if received {
					break
				}
			}
			if !a.wa.IsConnected() || ctx.Err() != nil {
				break
			}
			oldest, err := a.db.GetOldestMessageInfo(chat.JID)
			advanced := err == nil && oldest.MsgID != anchor.MsgID && !oldest.Timestamp.After(anchor.Timestamp)
			if gap {
				advanced = false
				if received {
					prior.GapNext = time.Now().Add(time.Minute)
					prior.GapResult = "response"
					prior.GapStamp, prior.GapRow = stamp, row
				} else {
					prior.GapNext = time.Now().Add(12 * time.Hour)
					prior.GapResult = "unanswered"
				}
			} else {
				next := bananaHistoryDelay(received, advanced, complete)
				prior.Next, prior.Result = next.Next, next.Result
			}
			state[chat.JID] = prior
			b, err := json.Marshal(state)
			if err != nil || os.WriteFile(file+".tmp", b, 0600) != nil || os.Rename(file+".tmp", file) != nil {
				return
			}
			if received || advanced {
				misses = 0
			} else {
				misses++
			}
			if misses >= 3 {
				if !bananaWait(ctx, 10*time.Minute) {
					return
				}
				break
			}
			if !bananaWait(ctx, 8*time.Second) {
				return
			}
		}
		if !tried && !bananaWait(ctx, time.Minute) {
			return
		}
	}
}
