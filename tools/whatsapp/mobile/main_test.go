package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/openclaw/wacli/internal/store"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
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

type fakeMedia struct {
	uploads            []whatsmeow.MediaType
	sent               []*waE2E.Message
	recipients         []types.JID
	uploadErr, sendErr error
	id                 types.MessageID
}

func (f *fakeMedia) Upload(_ context.Context, data []byte, kind whatsmeow.MediaType) (whatsmeow.UploadResponse, error) {
	f.uploads = append(f.uploads, kind)
	if f.uploadErr != nil {
		return whatsmeow.UploadResponse{}, f.uploadErr
	}
	return whatsmeow.UploadResponse{URL: "https://media.example/1", DirectPath: "/v/1", MediaKey: []byte("key"), FileEncSHA256: []byte("enc"), FileSHA256: []byte("sha"), FileLength: uint64(len(data))}, nil
}

func (f *fakeMedia) SendProtoMessage(_ context.Context, to types.JID, message *waE2E.Message) (types.MessageID, error) {
	f.recipients = append(f.recipients, to)
	f.sent = append(f.sent, message)
	if f.sendErr != nil {
		return "", f.sendErr
	}
	return f.id, nil
}

type recordingStore struct {
	messages []store.UpsertMessageParams
	kinds    []string
}

func (db *recordingStore) UpsertMessage(message store.UpsertMessageParams) error {
	db.messages = append(db.messages, message)
	return nil
}

func (db *recordingStore) UpsertChat(_, kind, _ string, _ time.Time) error {
	db.kinds = append(db.kinds, kind)
	return nil
}

const mediaPeer = "100@s.whatsapp.net"
const mediaGroup = "1@g.us"
const mediaOwner = "200@s.whatsapp.net"

func writeMedia(t *testing.T, name string, data []byte) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func photo(t *testing.T, width, height int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := range height {
		for x := range width {
			img.Set(x, y, color.RGBA{R: 200, G: 40, B: 40, A: 255})
		}
	}
	var out bytes.Buffer
	if err := jpeg.Encode(&out, img, nil); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func sendTo(t *testing.T, chat string, whatsapp *fakeMedia, db *recordingStore, path, mimeType, caption string, mentions ...string) (sendReceipt, error) {
	t.Helper()
	jid, err := types.ParseJID(chat)
	if err != nil {
		t.Fatal(err)
	}
	return sendMedia(context.Background(), whatsapp, db, jid, chat, mediaOwner, path, mimeType, caption, mentions)
}

func TestSendRequestsCarryTheFileAndItsType(t *testing.T) {
	var r request
	if err := json.Unmarshal([]byte(`{"op":"send","chat":"100@s.whatsapp.net","text":"Look","file":"/tmp/photo.jpg","mime":"image/jpeg"}`), &r); err != nil {
		t.Fatal(err)
	}
	if r.File != "/tmp/photo.jpg" || r.Mime != "image/jpeg" || r.Text != "Look" {
		t.Fatalf("request = %+v", r)
	}
}

func TestAPhotoSendsAnImageMessageWithItsCaptionSizeThumbnailAndUploadedKeys(t *testing.T) {
	path := writeMedia(t, "photo.jpg", photo(t, 200, 100))
	whatsapp := &fakeMedia{id: "server-1"}
	db := &recordingStore{}
	receipt, err := sendTo(t, mediaPeer, whatsapp, db, path, "", "Look")
	if err != nil {
		t.Fatal(err)
	}
	if receipt != (sendReceipt{ServerID: "server-1", LocalCopySaved: true}) {
		t.Fatalf("receipt = %+v", receipt)
	}
	if len(whatsapp.uploads) != 1 || whatsapp.uploads[0] != whatsmeow.MediaImage {
		t.Fatalf("uploads = %v", whatsapp.uploads)
	}
	if len(whatsapp.sent) != 1 || whatsapp.recipients[0].String() != mediaPeer {
		t.Fatalf("sent %d to %v", len(whatsapp.sent), whatsapp.recipients)
	}
	message := whatsapp.sent[0].GetImageMessage()
	if message == nil {
		t.Fatalf("message = %v", whatsapp.sent[0])
	}
	if message.GetCaption() != "Look" || message.GetWidth() != 200 || message.GetHeight() != 100 || message.GetMimetype() != "image/jpeg" {
		t.Fatalf("image = %v", message)
	}
	if message.GetURL() != "https://media.example/1" || message.GetDirectPath() != "/v/1" || string(message.GetMediaKey()) != "key" || string(message.GetFileEncSHA256()) != "enc" || string(message.GetFileSHA256()) != "sha" || message.GetFileLength() == 0 {
		t.Fatalf("upload keys = %v", message)
	}
	thumbnail, err := jpeg.DecodeConfig(bytes.NewReader(message.GetJPEGThumbnail()))
	if err != nil || thumbnail.Width != 96 || thumbnail.Height != 48 {
		t.Fatalf("thumbnail = %+v, %v", thumbnail, err)
	}
	if len(db.messages) != 1 || len(db.kinds) != 1 || db.kinds[0] != "dm" {
		t.Fatalf("recorded %+v as %v", db.messages, db.kinds)
	}
	saved := db.messages[0]
	if saved.ChatJID != mediaPeer || saved.MsgID != "server-1" || !saved.FromMe || saved.SenderJID != mediaOwner || saved.Timestamp.IsZero() {
		t.Fatalf("saved = %+v", saved)
	}
	if saved.MediaType != "image" || saved.Filename != "photo.jpg" || saved.MimeType != "image/jpeg" || saved.Text != "Look" || saved.MediaCaption != "Look" || saved.DisplayText != "Sent image" {
		t.Fatalf("saved = %+v", saved)
	}
	if saved.DirectPath != "/v/1" || string(saved.MediaKey) != "key" || string(saved.FileSHA256) != "sha" || string(saved.FileEncSHA256) != "enc" || saved.FileLength != message.GetFileLength() {
		t.Fatalf("saved = %+v", saved)
	}
}

func TestAVideoSendsAVideoMessageWithoutAnEmptyCaption(t *testing.T) {
	path := writeMedia(t, "clip.mp4", []byte("stand-in video bytes"))
	whatsapp := &fakeMedia{id: "server-2"}
	db := &recordingStore{}
	if _, err := sendTo(t, mediaPeer, whatsapp, db, path, "video/mp4", ""); err != nil {
		t.Fatal(err)
	}
	if len(whatsapp.uploads) != 1 || whatsapp.uploads[0] != whatsmeow.MediaVideo {
		t.Fatalf("uploads = %v", whatsapp.uploads)
	}
	message := whatsapp.sent[0].GetVideoMessage()
	if message == nil || message.Caption != nil || message.GetMimetype() != "video/mp4" || message.GetDirectPath() != "/v/1" || string(message.GetMediaKey()) != "key" {
		t.Fatalf("message = %v", whatsapp.sent[0])
	}
	saved := db.messages[0]
	if saved.MediaType != "video" || saved.Filename != "clip.mp4" || saved.MediaCaption != "" || saved.DisplayText != "Sent video" {
		t.Fatalf("saved = %+v", saved)
	}
}

func TestAnyOtherFileSendsADocumentNamedAfterIt(t *testing.T) {
	path := writeMedia(t, "notes.pdf", []byte("%PDF-1.4 stand-in"))
	whatsapp := &fakeMedia{id: "server-3"}
	db := &recordingStore{}
	if _, err := sendTo(t, mediaPeer, whatsapp, db, path, "", "  "); err != nil {
		t.Fatal(err)
	}
	if len(whatsapp.uploads) != 1 || whatsapp.uploads[0] != whatsmeow.MediaDocument {
		t.Fatalf("uploads = %v", whatsapp.uploads)
	}
	message := whatsapp.sent[0].GetDocumentMessage()
	if message == nil || message.Caption != nil || message.GetFileName() != "notes.pdf" || message.GetTitle() != "notes.pdf" || message.GetMimetype() != "application/pdf" {
		t.Fatalf("message = %v", whatsapp.sent[0])
	}
	if saved := db.messages[0]; saved.MediaType != "document" || saved.Filename != "notes.pdf" || saved.Text != "" {
		t.Fatalf("saved = %+v", saved)
	}
}

func TestMediaSentToAGroupIsRecordedAsAGroupChat(t *testing.T) {
	path := writeMedia(t, "photo.jpg", photo(t, 4, 4))
	whatsapp := &fakeMedia{id: "server-4"}
	db := &recordingStore{}
	if _, err := sendTo(t, mediaGroup, whatsapp, db, path, "image/jpeg", "Hi"); err != nil {
		t.Fatal(err)
	}
	if whatsapp.recipients[0].String() != mediaGroup || db.messages[0].ChatJID != mediaGroup || len(db.kinds) != 1 || db.kinds[0] != "group" {
		t.Fatalf("sent to %v, recorded %+v as %v", whatsapp.recipients, db.messages, db.kinds)
	}
}

func TestATransparentImageGetsAWhiteThumbnail(t *testing.T) {
	var transparent bytes.Buffer
	if err := png.Encode(&transparent, image.NewNRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	whatsapp := &fakeMedia{id: "server-5"}
	if _, err := sendTo(t, mediaPeer, whatsapp, &recordingStore{}, writeMedia(t, "clear.png", transparent.Bytes()), "", ""); err != nil {
		t.Fatal(err)
	}
	thumbnail, err := jpeg.Decode(bytes.NewReader(whatsapp.sent[0].GetImageMessage().GetJPEGThumbnail()))
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, _ := thumbnail.At(4, 4).RGBA()
	if r < 0xf000 || g < 0xf000 || b < 0xf000 {
		t.Fatalf("thumbnail pixel = %d %d %d, want white", r, g, b)
	}
}

func TestMediaThatCannotBeSentFailsBeforeUpload(t *testing.T) {
	oversized := filepath.Join(t.TempDir(), "large.mp4")
	if err := os.WriteFile(oversized, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(oversized, maxMediaBytes+1); err != nil {
		t.Fatal(err)
	}
	for name, file := range map[string]struct{ path, mime string }{
		"missing":     {filepath.Join(t.TempDir(), "missing.jpg"), "image/jpeg"},
		"empty":       {writeMedia(t, "empty.jpg", nil), "image/jpeg"},
		"directory":   {t.TempDir(), "image/jpeg"},
		"oversized":   {oversized, "video/mp4"},
		"undecodable": {writeMedia(t, "broken.jpg", []byte("not an image")), "image/jpeg"},
		"unsupported": {writeMedia(t, "photo.heic", []byte("stand-in heic bytes")), "image/heic"},
	} {
		whatsapp := &fakeMedia{id: "server-6"}
		db := &recordingStore{}
		if _, err := sendTo(t, mediaPeer, whatsapp, db, file.path, file.mime, "Look"); err == nil || !errors.As(err, new(notSent)) {
			t.Fatal("sent or not reported as unsent", name, err)
		}
		if len(whatsapp.uploads) != 0 || len(whatsapp.sent) != 0 || len(db.messages) != 0 {
			t.Fatal("reached WhatsApp", name)
		}
	}
}

func TestAFailedUploadSendsAndRecordsNothing(t *testing.T) {
	whatsapp := &fakeMedia{id: "server-7", uploadErr: errors.New("upload refused")}
	db := &recordingStore{}
	if _, err := sendTo(t, mediaPeer, whatsapp, db, writeMedia(t, "photo.jpg", photo(t, 4, 4)), "", ""); err == nil || err.Error() != "upload refused" || !errors.As(err, new(notSent)) {
		t.Fatalf("error = %v", err)
	}
	if len(whatsapp.sent) != 0 || len(db.messages) != 0 || len(db.kinds) != 0 {
		t.Fatal("sent or recorded after a failed upload")
	}
}

func TestAFailedOrUnconfirmedSendRecordsNothing(t *testing.T) {
	for _, whatsapp := range []*fakeMedia{{sendErr: errors.New("not connected"), id: "server-8"}, {}} {
		db := &recordingStore{}
		if _, err := sendTo(t, mediaPeer, whatsapp, db, writeMedia(t, "clip.mp4", []byte("stand-in")), "video/mp4", "Look"); err == nil || errors.As(err, new(notSent)) {
			t.Fatal("reported success or a certain failure", whatsapp.sendErr, err)
		}
		if len(whatsapp.sent) != 1 || len(db.messages) != 0 || len(db.kinds) != 0 {
			t.Fatal("recorded an unsent message", whatsapp.sendErr)
		}
	}
}

type fakeText struct {
	plain      []string
	protos     []*waE2E.Message
	recipients []types.JID
	sendErr    error
	id         types.MessageID
}

func (f *fakeText) SendText(_ context.Context, to types.JID, text string) (types.MessageID, error) {
	f.recipients = append(f.recipients, to)
	f.plain = append(f.plain, text)
	if f.sendErr != nil {
		return "", f.sendErr
	}
	return f.id, nil
}

func (f *fakeText) SendProtoMessage(_ context.Context, to types.JID, message *waE2E.Message) (types.MessageID, error) {
	f.recipients = append(f.recipients, to)
	f.protos = append(f.protos, message)
	if f.sendErr != nil {
		return "", f.sendErr
	}
	return f.id, nil
}

func TestSendRequestsCarryMentions(t *testing.T) {
	var r request
	if err := json.Unmarshal([]byte(`{"op":"send","chat":"1@g.us","text":"Hi @2","mentions":["2@lid","15550100123@s.whatsapp.net"]}`), &r); err != nil {
		t.Fatal(err)
	}
	if len(r.Mentions) != 2 || r.Mentions[0] != "2@lid" || r.Mentions[1] != "15550100123@s.whatsapp.net" {
		t.Fatalf("mentions = %v", r.Mentions)
	}
}

func TestTextMentionsUseExtendedTextMessageAndPlainTextStaysPlain(t *testing.T) {
	jid, err := types.ParseJID(mediaGroup)
	if err != nil {
		t.Fatal(err)
	}
	plainClient := &fakeText{id: "plain-1"}
	plainDB := &recordingStore{}
	receipt, err := sendText(context.Background(), plainClient, plainDB, jid, mediaGroup, mediaOwner, "Hello group", nil)
	if err != nil {
		t.Fatal(err)
	}
	if receipt != (sendReceipt{ServerID: "plain-1", LocalCopySaved: true}) || len(plainClient.plain) != 1 || plainClient.plain[0] != "Hello group" || len(plainClient.protos) != 0 {
		t.Fatalf("plain = %+v %+v %+v", receipt, plainClient.plain, plainClient.protos)
	}

	mentionClient := &fakeText{id: "mention-1"}
	mentionDB := &recordingStore{}
	mentions := []string{"15550100123@s.whatsapp.net", "42@lid", "15550100123@s.whatsapp.net"}
	receipt, err = sendText(context.Background(), mentionClient, mentionDB, jid, mediaGroup, mediaOwner, "Hi @15550100123 @42", mentions)
	if err != nil {
		t.Fatal(err)
	}
	if receipt != (sendReceipt{ServerID: "mention-1", LocalCopySaved: true}) || len(mentionClient.plain) != 0 || len(mentionClient.protos) != 1 {
		t.Fatalf("mention = %+v %+v %+v", receipt, mentionClient.plain, mentionClient.protos)
	}
	ext := mentionClient.protos[0].GetExtendedTextMessage()
	if ext == nil || ext.GetText() != "Hi @15550100123 @42" {
		t.Fatalf("extended = %v", mentionClient.protos[0])
	}
	got := ext.GetContextInfo().GetMentionedJID()
	if len(got) != 2 || got[0] != "15550100123@s.whatsapp.net" || got[1] != "42@lid" {
		t.Fatalf("mentionedJID = %v", got)
	}
}

func TestMediaMessagesAttachContextInfoMentionedJID(t *testing.T) {
	mentions := []string{"15550100123@s.whatsapp.net", "42@lid"}

	imageClient := &fakeMedia{id: "img-1"}
	if _, err := sendTo(t, mediaGroup, imageClient, &recordingStore{}, writeMedia(t, "photo.jpg", photo(t, 12, 12)), "image/jpeg", "Look @42", mentions...); err != nil {
		t.Fatal(err)
	}
	imgMentions := imageClient.sent[0].GetImageMessage().GetContextInfo().GetMentionedJID()
	if len(imgMentions) != 2 || imgMentions[0] != mentions[0] || imgMentions[1] != mentions[1] {
		t.Fatalf("image mentions = %v", imgMentions)
	}

	videoClient := &fakeMedia{id: "vid-1"}
	if _, err := sendTo(t, mediaGroup, videoClient, &recordingStore{}, writeMedia(t, "clip.mp4", []byte("stand-in video")), "video/mp4", "Watch @42", mentions...); err != nil {
		t.Fatal(err)
	}
	vidMentions := videoClient.sent[0].GetVideoMessage().GetContextInfo().GetMentionedJID()
	if len(vidMentions) != 2 || vidMentions[0] != mentions[0] || vidMentions[1] != mentions[1] {
		t.Fatalf("video mentions = %v", vidMentions)
	}

	docClient := &fakeMedia{id: "doc-1"}
	if _, err := sendTo(t, mediaGroup, docClient, &recordingStore{}, writeMedia(t, "notes.pdf", []byte("%PDF-1.4")), "application/pdf", "Read @42", mentions...); err != nil {
		t.Fatal(err)
	}
	docMentions := docClient.sent[0].GetDocumentMessage().GetContextInfo().GetMentionedJID()
	if len(docMentions) != 2 || docMentions[0] != mentions[0] || docMentions[1] != mentions[1] {
		t.Fatalf("document mentions = %v", docMentions)
	}
}

func TestInvalidMentionJIDsFailBeforeSendingOrUploading(t *testing.T) {
	jid, err := types.ParseJID(mediaGroup)
	if err != nil {
		t.Fatal(err)
	}
	path := writeMedia(t, "photo.jpg", photo(t, 4, 4))
	for _, bad := range []string{"", " ", "123@g.us", "123@broadcast", "123@newsletter", "alice@s.whatsapp.net", "123:1@s.whatsapp.net", "not-a-jid"} {
		textClient := &fakeText{id: "t"}
		if _, err := sendText(context.Background(), textClient, &recordingStore{}, jid, mediaGroup, mediaOwner, "Hi", []string{bad}); err == nil || !errors.As(err, new(notSent)) {
			t.Fatalf("text accepted invalid mention %q: %v", bad, err)
		}
		if len(textClient.plain) != 0 || len(textClient.protos) != 0 {
			t.Fatalf("text sent with invalid mention %q", bad)
		}
		mediaClient := &fakeMedia{id: "m"}
		if _, err := sendTo(t, mediaGroup, mediaClient, &recordingStore{}, path, "image/jpeg", "Hi", bad); err == nil || !errors.As(err, new(notSent)) {
			t.Fatalf("media accepted invalid mention %q: %v", bad, err)
		}
		if len(mediaClient.uploads) != 0 || len(mediaClient.sent) != 0 {
			t.Fatalf("media uploaded or sent with invalid mention %q", bad)
		}
	}
}

func TestQuotedReplyAndForwardCarryContextInfo(t *testing.T) {
	jid, err := types.ParseJID(mediaGroup)
	if err != nil {
		t.Fatal(err)
	}
	quoteClient := &fakeText{id: "reply-1"}
	quoteDB := &recordingStore{}
	receipt, err := sendQuotedText(context.Background(), quoteClient, quoteDB, jid, mediaGroup, mediaOwner, "Count me in", nil, "orig-42", "42@lid", "Shall we come say hi?")
	if err != nil || receipt.ServerID != "reply-1" {
		t.Fatalf("reply = %+v err = %v", receipt, err)
	}
	if len(quoteClient.protos) != 1 {
		t.Fatalf("expected 1 proto message, got %d", len(quoteClient.protos))
	}
	ctxInfo := quoteClient.protos[0].GetExtendedTextMessage().GetContextInfo()
	if ctxInfo.GetStanzaID() != "orig-42" || ctxInfo.GetParticipant() != "42@lid" || ctxInfo.GetQuotedMessage().GetConversation() != "Shall we come say hi?" {
		t.Fatalf("unexpected quote context: %+v", ctxInfo)
	}
	if len(quoteDB.messages) != 1 || quoteDB.messages[0].QuotedMsgID != "orig-42" || quoteDB.messages[0].QuotedSenderJID != "42@lid" {
		t.Fatalf("unexpected stored reply: %+v", quoteDB.messages)
	}

	destJID, err := types.ParseJID("15550100123@s.whatsapp.net")
	if err != nil {
		t.Fatal(err)
	}
	fwdClient := &fakeText{id: "fwd-1"}
	fwdDB := &recordingStore{}
	fwdReceipt, err := forwardText(context.Background(), fwdClient, fwdDB, destJID, destJID.String(), mediaOwner, "See you Sunday")
	if err != nil || fwdReceipt.ServerID != "fwd-1" {
		t.Fatalf("forward = %+v err = %v", fwdReceipt, err)
	}
	if !fwdClient.protos[0].GetExtendedTextMessage().GetContextInfo().GetIsForwarded() {
		t.Fatalf("expected IsForwarded flag on forwarded message")
	}
}
