package app

import (
	"github.com/openclaw/wacli/internal/store"
	"github.com/openclaw/wacli/internal/wa"
	waProto "go.mau.fi/whatsmeow/binary/proto"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/proto/waWeb"
	"go.mau.fi/whatsmeow/types"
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

func TestBananaHistoryContentlessRecordsAreClassifiedAndLeaveTheChatUntouched(t *testing.T) {
	a := newTestApp(t)
	a.wa = newFakeWA()
	chat := "123@g.us"
	owner := "15550001111@s.whatsapp.net"
	written := time.Date(2026, 10, 1, 9, 0, 0, 0, time.UTC)
	record := func(id string, minutes int, sender string, payload *waProto.Message, stub waWeb.WebMessageInfo_StubType) *waHistorySync.HistorySyncMsg {
		info := &waWeb.WebMessageInfo{
			Key:              &waCommon.MessageKey{ID: proto.String(id), RemoteJID: proto.String(chat), FromMe: proto.Bool(false), Participant: proto.String(sender)},
			MessageTimestamp: proto.Uint64(uint64(written.Add(time.Duration(minutes) * time.Minute).Unix())),
			Message:          payload,
		}
		if stub != 0 {
			info.MessageStubType = stub.Enum()
		}
		return &waHistorySync.HistorySyncMsg{Message: info}
	}
	secret := func() *waProto.Message {
		return &waProto.Message{MessageContextInfo: &waProto.MessageContextInfo{MessageSecret: []byte{1, 2, 3}}}
	}
	want := map[string]string{
		"written":   "",
		"absent":    "empty",
		"vacant":    "empty",
		"context":   "messageContextInfo",
		"wrapped":   "messageContextInfo",
		"stub":      "stub:GROUP_PARTICIPANT_ADD",
		"stubbed":   "stub:GROUP_PARTICIPANT_ADD",
		"unhandled": "stickerSyncRmrMessage",
	}
	page := &events.HistorySync{Data: &waHistorySync.HistorySync{SyncType: waHistorySync.HistorySync_FULL.Enum(),
		Conversations: []*waHistorySync.Conversation{{ID: proto.String(chat), UnreadCount: proto.Uint32(1), Messages: []*waHistorySync.HistorySyncMsg{
			record("written", 0, "15550002222@s.whatsapp.net", &waProto.Message{Conversation: proto.String("Hello")}, 0),
			record("absent", 1, owner, nil, 0),
			record("vacant", 2, owner, &waProto.Message{}, 0),
			record("context", 3, owner, secret(), 0),
			record("wrapped", 4, owner, &waProto.Message{EphemeralMessage: &waProto.FutureProofMessage{Message: secret()}}, 0),
			record("stub", 5, owner, nil, waWeb.WebMessageInfo_GROUP_PARTICIPANT_ADD),
			record("stubbed", 6, owner, secret(), waWeb.WebMessageInfo_GROUP_PARTICIPANT_ADD),
			record("unhandled", 7, owner, &waProto.Message{StickerSyncRmrMessage: &waProto.StickerSyncRMRMessage{Filehash: []string{"abc"}}}, 0),
		}}}}}
	for range 2 {
		a.handleHistorySync(t.Context(), SyncOptions{}, page, new(atomic.Int64), new(atomic.Int64), func(string, string) {})
	}
	listed, err := a.db.ListMessagesPage("list", store.ListMessagesParams{ChatJID: chat, Limit: 20}, "")
	if err != nil || len(listed.Messages) != len(want) {
		t.Fatalf("history page: %d %v", len(listed.Messages), err)
	}
	for _, row := range listed.Messages {
		if row.PayloadKind != want[row.MsgID] {
			t.Fatalf("%s classified as %q, want %q", row.MsgID, row.PayloadKind, want[row.MsgID])
		}
		if row.MsgID != "written" && (row.FromMe || row.SenderJID != owner || row.DisplayText != "(message)" || row.Text != "") {
			t.Fatalf("%s changed shape: %+v", row.MsgID, row)
		}
	}
	live := func(id string, payload *waProto.Message) wa.ParsedMessage {
		group, _ := types.ParseJID(chat)
		sender, _ := types.ParseJID(owner)
		return wa.ParseLiveMessage(&events.Message{Info: types.MessageInfo{MessageSource: types.MessageSource{Chat: group, Sender: sender, IsGroup: true},
			ID: id, Timestamp: written.Add(time.Hour)}, Message: payload})
	}
	for id, payload := range map[string]*waProto.Message{"live-absent": nil, "live-vacant": {}, "live-context": secret()} {
		parsed := live(id, payload)
		expected := "empty"
		if id == "live-context" {
			expected = "messageContextInfo"
		}
		if parsed.PayloadKind != expected || parsed.UnhandledPayload != "" {
			t.Fatalf("%s classified as %q with warning %q", id, parsed.PayloadKind, parsed.UnhandledPayload)
		}
		if a.shouldIncrementLiveUnread(t.Context(), parsed) {
			t.Fatalf("%s counted as unread", id)
		}
		if err := a.storeParsedMessage(t.Context(), parsed, messageStoreOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if text := live("live-text", &waProto.Message{Conversation: proto.String("Hello")}); text.PayloadKind != "" {
		t.Fatalf("a text message was classified as %q", text.PayloadKind)
	}
	got, err := a.db.GetChat(chat)
	if err != nil || got.UnreadCount != 1 || !got.LastMessageTS.Equal(written) {
		t.Fatalf("contentless records moved the chat: %+v %v", got, err)
	}
}
