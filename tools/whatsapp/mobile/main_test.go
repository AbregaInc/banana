package main

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/openclaw/wacli/internal/store"
	wastore "go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
)

func TestReaderAndSenderRequireTheLinkedOwner(t *testing.T) {
	for _, op := range []string{"send", "read", "read-receipts"} {
		r := request{Op: op, Owner: "100@s.whatsapp.net"}
		if !r.allowsLinkedAccount("100:1@s.whatsapp.net") || r.allowsLinkedAccount("200@s.whatsapp.net") || r.allowsLinkedAccount("") {
			t.Fatal("wrong account scope", op)
		}
	}
}

func TestOfflineArchive(t *testing.T) {
	previous := wastore.DeviceProps.Os
	t.Cleanup(func() { wastore.DeviceProps.Os = previous })
	if _, err := call(request{Op: "open", Directory: t.TempDir(), DeviceLabel: "Banana - iPad"}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close(); client = nil })
	if wastore.DeviceProps.GetOs() != "Banana - iPad" {
		t.Fatal("missing linked device label")
	}
	result, err := call(request{Op: "resume"})
	if err != nil || result.(status).Linked || running {
		t.Fatal("unlinked archive started a session", err)
	}
	now := time.Now().Truncate(time.Second)
	const group = "1@g.us"
	for _, chat := range []string{group, "2@g.us"} {
		if err := client.DB().UpsertChat(chat, "group", "Study group", now); err != nil {
			t.Fatal(err)
		}
	}
	if err := client.DB().SetChatUnread(group, true); err != nil {
		t.Fatal(err)
	}
	result, err = call(request{Op: "chats", Unread: true})
	if err != nil {
		t.Fatal(err)
	}
	chats := result.([]store.Chat)
	if len(chats) != 1 || chats[0].JID != group {
		t.Fatal(chats)
	}
	for index, id := range []string{"earlier", "later"} {
		if err := client.DB().UpsertMessage(store.UpsertMessageParams{ChatJID: group, MsgID: id, SenderJID: "3@lid", Text: id, Timestamp: now.Add(time.Duration(index) * time.Second)}); err != nil {
			t.Fatal(err)
		}
	}
	result, err = call(request{Op: "history", Chat: group, Limit: 1})
	if err != nil {
		t.Fatal(err)
	}
	page := result.(store.MessagePage)
	if len(page.Messages) != 1 || page.Messages[0].MsgID != "later" || !page.Page.HasMore {
		t.Fatal(page)
	}
	found, err := call(request{Op: "chats", Text: "earlier", Limit: 10})
	if err != nil || len(found.([]store.Chat)) != 1 {
		t.Fatal("message search", found, err)
	}
	if err := client.DB().SetChatUnread(group, false); err != nil {
		t.Fatal(err)
	}
	retained, err := call(request{Op: "chat", Chat: group})
	if err != nil || retained.(store.Chat).Unread {
		t.Fatal("read selection", retained, err)
	}
	filtered, err := call(request{Op: "chats", Unread: true})
	if err != nil || len(filtered.([]store.Chat)) != 0 {
		t.Fatal("read chat in unread results", filtered, err)
	}
	if err := client.DB().SetChatArchived(group, true); err != nil {
		t.Fatal(err)
	}
	inbox, err := call(request{Op: "chats", Limit: 10})
	if err != nil || len(inbox.([]store.Chat)) != 1 || inbox.([]store.Chat)[0].Archived {
		t.Fatal("archive leaked into inbox", err)
	}
	matches, err := call(request{Op: "chats", Text: "earlier", Limit: 10})
	if err != nil || len(matches.([]store.Chat)) != 1 || !matches.([]store.Chat)[0].Archived {
		t.Fatal("archived chat missing from search", err)
	}
	for _, op := range []string{"send", "read", "read-receipts", "vote", "react", "mark-unread", "mark-read", "archive", "unarchive"} {
		if _, err = call(request{Op: op, Chat: group, Text: "example", Message: "later"}); err == nil {
			t.Fatal("accepted offline action", op)
		}
	}
}

func TestUnlinkClearsArchive(t *testing.T) {
	dir := t.TempDir()
	t.Cleanup(func() {
		if client != nil {
			client.Close()
			client = nil
		}
	})
	if _, err := call(request{Op: "open", Directory: dir}); err != nil {
		t.Fatal(err)
	}
	linkedPath := filepath.Join(dir, "linked")
	if err := os.WriteFile(linkedPath, []byte("123@s.whatsapp.net"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := call(request{Op: "unlink", Directory: dir}); err != nil {
		t.Fatal(err)
	}
	if client != nil {
		t.Fatal("expected client cleared after unlink")
	}
	if _, err := os.Stat(linkedPath); !os.IsNotExist(err) {
		t.Fatalf("expected linked marker removed, got err=%v", err)
	}
	res, err := call(request{Op: "open", Directory: dir})
	if err != nil {
		t.Fatal(err)
	}
	st := res.(status)
	if st.Linked || st.Owner != "" {
		t.Fatalf("expected unlinked clean state after reopen, got %+v", st)
	}
}

type localCopyStore struct {
	messageErr, chatErr error
}

func (db localCopyStore) UpsertMessage(store.UpsertMessageParams) error {
	return db.messageErr
}

func (db localCopyStore) UpsertChat(string, string, string, time.Time) error {
	return db.chatErr
}

func TestAcknowledgmentSurvivesLocalWriteFailure(t *testing.T) {
	for _, db := range []localCopyStore{
		{messageErr: os.ErrPermission},
		{chatErr: os.ErrPermission},
		{},
	} {
		receipt := recordSent(db, store.UpsertMessageParams{MsgID: "server-1"}, "dm")
		if receipt.ServerID != "server-1" || receipt.LocalCopySaved != (db == (localCopyStore{})) {
			t.Fatal(receipt)
		}
	}
}

func TestWriteLinkedMarker(t *testing.T) {
	dir := t.TempDir()
	linkedPath := filepath.Join(dir, "linked")
	tmpPath := linkedPath + ".tmp"

	if err := writeLinkedMarker("", "15550100001@s.whatsapp.net"); err != nil {
		t.Fatal(err)
	}
	if err := writeLinkedMarker(dir, "   "); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(linkedPath); !os.IsNotExist(err) {
		t.Fatalf("expected no marker for empty inputs, got err=%v", err)
	}

	if err := os.WriteFile(linkedPath, []byte(" \n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := writeLinkedMarker(dir, " 15550100001@s.whatsapp.net "); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(linkedPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "15550100001@s.whatsapp.net" {
		t.Fatalf("unexpected marker contents: %q", string(data))
	}
	if _, err := os.Stat(tmpPath); !os.IsNotExist(err) {
		t.Fatalf("expected temp file removed after rename, got err=%v", err)
	}

	if err := writeLinkedMarker(dir, "15550100001@s.whatsapp.net"); err != nil {
		t.Fatal(err)
	}
	if err := writeLinkedMarker(dir, "15550100002@s.whatsapp.net"); err != nil {
		t.Fatal(err)
	}
	updated, err := os.ReadFile(linkedPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(updated) != "15550100002@s.whatsapp.net" {
		t.Fatalf("expected stale marker overwritten, got %q", string(updated))
	}
}

func TestAFreshDirectoryOpensAnUnlinkedStoreWithIdentityAndAChangeJournal(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "WhatsApp")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := call(request{Op: "open", Directory: dir}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close(); client = nil })
	count := func(file, query string) int {
		db, err := sql.Open("sqlite3", filepath.Join(dir, file))
		if err != nil {
			t.Fatal(err)
		}
		defer db.Close()
		var n int
		if err := db.QueryRow(query).Scan(&n); err != nil {
			t.Fatal(file, query, err)
		}
		return n
	}
	if count("session.db", "SELECT count(*) FROM whatsmeow_device") != 0 {
		t.Fatal("a fresh store holds a device")
	}
	if count("wacli.db", "SELECT count(*) FROM retrieval_state WHERE id=1 AND store_id<>''") != 1 {
		t.Fatal("a fresh store has no identity")
	}
	if count("wacli.db", "SELECT count(*) FROM change_state WHERE id=1") != 1 || count("wacli.db", "SELECT count(*) FROM message_changes") != 0 {
		t.Fatal("a fresh store has no empty change journal")
	}
	now := time.Now().Truncate(time.Second)
	if err := client.DB().UpsertChat("1@g.us", "group", "Study group", now); err != nil {
		t.Fatal(err)
	}
	for _, text := range []string{"first", "edited"} {
		if err := client.DB().UpsertMessage(store.UpsertMessageParams{ChatJID: "1@g.us", MsgID: "one", SenderJID: "3@lid", Text: text, Timestamp: now}); err != nil {
			t.Fatal(err)
		}
	}
	if count("wacli.db", "SELECT count(*) FROM messages") != 1 || count("wacli.db", "SELECT max(rowid) FROM messages") != 1 {
		t.Fatal("a rewritten message moved")
	}
	if count("wacli.db", "SELECT count(*) FROM message_changes WHERE chat_jid='1@g.us' AND msg_id='one' AND operation='upsert'") != 2 {
		t.Fatal("a rewritten message left no change record")
	}
}

type receiptCall struct {
	chat    string
	through string
}

type fakeReceipts struct {
	calls []receiptCall
	count int
	kind  types.ReceiptType
	err   error
}

func (f *fakeReceipts) MarkChatReadWithReceipts(_ context.Context, chat types.JID) (int, types.ReceiptType, error) {
	f.calls = append(f.calls, receiptCall{chat: chat.String()})
	return f.count, f.kind, f.err
}

func (f *fakeReceipts) MarkChatReadWithReceiptsThrough(_ context.Context, chat types.JID, through string) (int, types.ReceiptType, error) {
	f.calls = append(f.calls, receiptCall{chat: chat.String(), through: through})
	return f.count, f.kind, f.err
}

func TestReadReceiptsAcknowledgeWhatWasShownAndReportIt(t *testing.T) {
	group := types.NewJID("120363000000000001", types.GroupServer)
	fake := &fakeReceipts{count: 2, kind: "unknown"}
	result, err := readReceipts(context.Background(), fake, group, "3EB0VISIBLE")
	if err != nil {
		t.Fatal(err)
	}
	if len(fake.calls) != 1 || fake.calls[0] != (receiptCall{chat: group.String(), through: "3EB0VISIBLE"}) {
		t.Fatalf("calls = %+v, want receipts through the shown message", fake.calls)
	}
	if result["ok"] != true || result["action"] != "mark-read" || result["chat"] != group.String() || result["receipts"] != 2 || result["receipt"] != "unknown" {
		t.Fatalf("result = %+v", result)
	}
}

func TestMarkReadReceiptsCoverEveryUnreadMessage(t *testing.T) {
	chat := types.NewJID("15550001111", types.DefaultUserServer)
	fake := &fakeReceipts{count: 0}
	result, err := readReceipts(context.Background(), fake, chat, "")
	if err != nil {
		t.Fatal(err)
	}
	if len(fake.calls) != 1 || fake.calls[0] != (receiptCall{chat: chat.String()}) {
		t.Fatalf("calls = %+v, want receipts for the whole chat", fake.calls)
	}
	if result["receipts"] != 0 {
		t.Fatalf("result = %+v", result)
	}
	if _, named := result["receipt"]; named {
		t.Fatalf("result = %+v, want no receipt kind when nothing was sent", result)
	}
}

func TestReadReceiptsPassTheFailureBack(t *testing.T) {
	fake := &fakeReceipts{err: errors.New("not connected")}
	if _, err := readReceipts(context.Background(), fake, types.NewJID("15550001111", types.DefaultUserServer), "3EB0VISIBLE"); err == nil || err.Error() != "not connected" {
		t.Fatalf("error = %v", err)
	}
}
