package main

import "C"
import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/openclaw/wacli/internal/app"
	"github.com/openclaw/wacli/internal/store"
	"github.com/openclaw/wacli/internal/wa"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	wastore "go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types"
	"image"
	"image/draw"
	"image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type request struct {
	Op, Directory, DeviceLabel, Phone, Chat, Text, Message, Owner, File, Mime string
	Quote, QuoteSender, QuoteText, Destination                                string
	Limit                                                                     int
	Unread                                                                    bool
	Options, Mentions                                                         []string
}

func (r request) allowsLinkedAccount(jid string) bool {
	if r.Op != "read" && r.Op != "read-receipts" && r.Op != "send" && r.Op != "forward" {
		return true
	}
	linked, err := types.ParseJID(jid)
	return err == nil && !linked.IsEmpty() && linked.ToNonAD().String() == r.Owner
}

type status struct {
	Owner          string `json:"linked_jid"`
	Phase          string
	Code           string
	Online, Linked bool
}

type sendReceipt struct {
	ServerID       string `json:"serverID"`
	LocalCopySaved bool   `json:"localCopySaved"`
}

type readReceiptApp interface {
	MarkChatReadWithReceipts(context.Context, types.JID) (int, types.ReceiptType, error)
	MarkChatReadWithReceiptsThrough(context.Context, types.JID, string) (int, types.ReceiptType, error)
}

func readReceipts(ctx context.Context, a readReceiptApp, jid types.JID, through string) (map[string]any, error) {
	var count int
	var kind types.ReceiptType
	var err error
	if through != "" {
		count, kind, err = a.MarkChatReadWithReceiptsThrough(ctx, jid, through)
	} else {
		count, kind, err = a.MarkChatReadWithReceipts(ctx, jid)
	}
	if err != nil {
		return nil, err
	}
	result := map[string]any{"ok": true, "action": "mark-read", "chat": jid.String(), "receipts": count}
	if kind != "" {
		result["receipt"] = string(kind)
	}
	return result, nil
}

type messageStore interface {
	UpsertMessage(store.UpsertMessageParams) error
	UpsertChat(string, string, string, time.Time) error
}

func recordSent(db messageStore, message store.UpsertMessageParams, kind string) sendReceipt {
	messageErr := db.UpsertMessage(message)
	chatErr := db.UpsertChat(message.ChatJID, kind, "", message.Timestamp)
	return sendReceipt{ServerID: message.MsgID, LocalCopySaved: messageErr == nil && chatErr == nil}
}

func chatKind(jid types.JID) string {
	if jid.Server == types.GroupServer {
		return "group"
	}
	return "dm"
}

const maxMediaBytes = 100 << 20
const mediaSendTimeout = 10 * time.Minute
const thumbnailSide = 96
const thumbnailMaxSourcePixels = 40_000_000

type mediaClient interface {
	Upload(context.Context, []byte, whatsmeow.MediaType) (whatsmeow.UploadResponse, error)
	SendProtoMessage(context.Context, types.JID, *waE2E.Message) (types.MessageID, error)
}

type imagePreview struct {
	width, height uint32
	thumbnail     []byte
}

func readMedia(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("Not a file")
	}
	tooLarge := fmt.Errorf("File is larger than %d MB", maxMediaBytes>>20)
	if info.Size() > maxMediaBytes {
		return nil, tooLarge
	}
	data, err := io.ReadAll(io.LimitReader(file, maxMediaBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > maxMediaBytes {
		return nil, tooLarge
	}
	if len(data) == 0 {
		return nil, errors.New("Empty file")
	}
	return data, nil
}

func mediaKind(mimeType string) (string, whatsmeow.MediaType) {
	switch {
	case strings.HasPrefix(mimeType, "image/"):
		return "image", whatsmeow.MediaImage
	case strings.HasPrefix(mimeType, "video/"):
		return "video", whatsmeow.MediaVideo
	}
	return "document", whatsmeow.MediaDocument
}

func previewImage(data []byte) (imagePreview, error) {
	config, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Width <= 0 || config.Height <= 0 {
		return imagePreview{}, errors.New("Unsupported image format")
	}
	preview := imagePreview{width: uint32(config.Width), height: uint32(config.Height)}
	if config.Width <= thumbnailMaxSourcePixels/config.Height {
		preview.thumbnail = jpegThumbnail(data)
	}
	return preview, nil
}

func thumbnailSize(width, height int) (int, int) {
	if width <= thumbnailSide && height <= thumbnailSide {
		return width, height
	}
	if width >= height {
		return thumbnailSide, max(1, height*thumbnailSide/width)
	}
	return max(1, width*thumbnailSide/height), thumbnailSide
}

func jpegThumbnail(data []byte) []byte {
	source, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil
	}
	bounds := source.Bounds()
	width, height := thumbnailSize(bounds.Dx(), bounds.Dy())
	frame := image.Rect(0, 0, width, height)
	scaled := image.NewRGBA(frame)
	for y := range height {
		for x := range width {
			scaled.Set(x, y, source.At(bounds.Min.X+x*bounds.Dx()/width, bounds.Min.Y+y*bounds.Dy()/height))
		}
	}
	canvas := image.NewRGBA(frame)
	draw.Draw(canvas, frame, image.White, image.Point{}, draw.Src)
	draw.Draw(canvas, frame, scaled, image.Point{}, draw.Over)
	var out bytes.Buffer
	if err := jpeg.Encode(&out, canvas, &jpeg.Options{Quality: 75}); err != nil {
		return nil
	}
	return out.Bytes()
}

type textClient interface {
	SendText(context.Context, types.JID, string) (types.MessageID, error)
	SendProtoMessage(context.Context, types.JID, *waE2E.Message) (types.MessageID, error)
}

func validateMentions(values []string) ([]string, error) {
	if len(values) == 0 {
		return nil, nil
	}
	seen := make(map[string]struct{}, len(values))
	out := make([]string, 0, len(values))
	for _, raw := range values {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" {
			return nil, errors.New("Invalid mention recipient")
		}
		jid, err := types.ParseJID(trimmed)
		if err != nil || jid.User == "" || jid.Device != 0 || jid.RawAgent != 0 ||
			(jid.Server != types.DefaultUserServer && jid.Server != types.HiddenUserServer) {
			return nil, errors.New("Invalid mention recipient")
		}
		for i := 0; i < len(jid.User); i++ {
			if jid.User[i] < '0' || jid.User[i] > '9' {
				return nil, errors.New("Invalid mention recipient")
			}
		}
		normalized := jid.ToNonAD().String()
		if _, ok := seen[normalized]; ok {
			continue
		}
		seen[normalized] = struct{}{}
		out = append(out, normalized)
	}
	return out, nil
}

func sendContext(mentions []string, quoteID, quoteSender, quoteText string) *waE2E.ContextInfo {
	if len(mentions) == 0 && quoteID == "" {
		return nil
	}
	info := &waE2E.ContextInfo{}
	if len(mentions) > 0 {
		info.MentionedJID = append([]string(nil), mentions...)
	}
	if quoteID != "" {
		info.StanzaID = new(quoteID)
		if quoteSender != "" {
			info.Participant = new(quoteSender)
		}
		if quoteText != "" {
			info.QuotedMessage = &waE2E.Message{Conversation: new(quoteText)}
		}
	}
	return info
}

func mediaMessage(kind string, upload whatsmeow.UploadResponse, mimeType, name, caption string, preview imagePreview, mentions []string, quoteID, quoteSender, quoteText string) *waE2E.Message {
	var captionField *string
	if caption != "" {
		captionField = new(caption)
	}
	contextInfo := sendContext(mentions, quoteID, quoteSender, quoteText)
	switch kind {
	case "image":
		return &waE2E.Message{ImageMessage: &waE2E.ImageMessage{URL: new(upload.URL), DirectPath: new(upload.DirectPath), MediaKey: upload.MediaKey, FileEncSHA256: upload.FileEncSHA256, FileSHA256: upload.FileSHA256, FileLength: new(upload.FileLength), Mimetype: new(mimeType), Caption: captionField, Width: new(preview.width), Height: new(preview.height), JPEGThumbnail: preview.thumbnail, ContextInfo: contextInfo}}
	case "video":
		return &waE2E.Message{VideoMessage: &waE2E.VideoMessage{URL: new(upload.URL), DirectPath: new(upload.DirectPath), MediaKey: upload.MediaKey, FileEncSHA256: upload.FileEncSHA256, FileSHA256: upload.FileSHA256, FileLength: new(upload.FileLength), Mimetype: new(mimeType), Caption: captionField, ContextInfo: contextInfo}}
	}
	return &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{URL: new(upload.URL), DirectPath: new(upload.DirectPath), MediaKey: upload.MediaKey, FileEncSHA256: upload.FileEncSHA256, FileSHA256: upload.FileSHA256, FileLength: new(upload.FileLength), Mimetype: new(mimeType), Caption: captionField, FileName: new(name), Title: new(name), ContextInfo: contextInfo}}
}

type notSent struct{ error }

func (n notSent) Unwrap() error { return n.error }

func sendText(ctx context.Context, whatsapp textClient, db messageStore, jid types.JID, chat, linked, text string, mentions []string) (sendReceipt, error) {
	return sendQuotedText(ctx, whatsapp, db, jid, chat, linked, text, mentions, "", "", "")
}

func sendQuotedText(ctx context.Context, whatsapp textClient, db messageStore, jid types.JID, chat, linked, text string, mentions []string, quoteID, quoteSender, quoteText string) (sendReceipt, error) {
	if strings.TrimSpace(text) == "" {
		return sendReceipt{}, notSent{errors.New("Empty message")}
	}
	validated, err := validateMentions(mentions)
	if err != nil {
		return sendReceipt{}, notSent{err}
	}
	contextInfo := sendContext(validated, quoteID, quoteSender, quoteText)
	var id types.MessageID
	if contextInfo != nil {
		msg := &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: new(text), ContextInfo: contextInfo}}
		id, err = whatsapp.SendProtoMessage(ctx, jid, msg)
	} else {
		id, err = whatsapp.SendText(ctx, jid, text)
	}
	if err != nil {
		return sendReceipt{}, err
	}
	if id == "" {
		return sendReceipt{}, errors.New("WhatsApp did not confirm delivery")
	}
	display := text
	if quoteID != "" && strings.TrimSpace(quoteText) != "" {
		display = "> " + strings.TrimSpace(quoteText) + "\n" + text
	}
	return recordSent(db, store.UpsertMessageParams{ChatJID: chat, MsgID: id, Timestamp: time.Now(), FromMe: true, SenderJID: linked, Text: text, DisplayText: display, QuotedMsgID: quoteID, QuotedSenderJID: quoteSender}, chatKind(jid)), nil
}

func forwardText(ctx context.Context, whatsapp textClient, db messageStore, destination types.JID, destChat, linked, text string) (sendReceipt, error) {
	if strings.TrimSpace(text) == "" {
		return sendReceipt{}, notSent{errors.New("Only text messages can be forwarded without a paired Mac")}
	}
	msg := &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{
		Text:        new(text),
		ContextInfo: &waE2E.ContextInfo{IsForwarded: new(true)},
	}}
	id, err := whatsapp.SendProtoMessage(ctx, destination, msg)
	if err != nil {
		return sendReceipt{}, err
	}
	if id == "" {
		return sendReceipt{}, errors.New("WhatsApp did not confirm delivery")
	}
	return recordSent(db, store.UpsertMessageParams{ChatJID: destChat, MsgID: id, Timestamp: time.Now(), FromMe: true, SenderJID: linked, Text: text, DisplayText: text}, chatKind(destination)), nil
}

func sendMedia(ctx context.Context, whatsapp mediaClient, db messageStore, jid types.JID, chat, linked, path, mimeType, caption string, mentions []string) (sendReceipt, error) {
	return sendQuotedMedia(ctx, whatsapp, db, jid, chat, linked, path, mimeType, caption, mentions, "", "", "")
}

func sendQuotedMedia(ctx context.Context, whatsapp mediaClient, db messageStore, jid types.JID, chat, linked, path, mimeType, caption string, mentions []string, quoteID, quoteSender, quoteText string) (sendReceipt, error) {
	validated, err := validateMentions(mentions)
	if err != nil {
		return sendReceipt{}, notSent{err}
	}
	data, err := readMedia(path)
	if err != nil {
		return sendReceipt{}, notSent{err}
	}
	mimeType = strings.ToLower(strings.TrimSpace(mimeType))
	if mimeType == "" {
		mimeType = http.DetectContentType(data)
	}
	if strings.TrimSpace(caption) == "" {
		caption = ""
	}
	kind, uploadType := mediaKind(mimeType)
	var preview imagePreview
	if kind == "image" {
		if preview, err = previewImage(data); err != nil {
			return sendReceipt{}, notSent{err}
		}
	}
	upload, err := whatsapp.Upload(ctx, data, uploadType)
	if err != nil {
		return sendReceipt{}, notSent{err}
	}
	name := filepath.Base(path)
	id, err := whatsapp.SendProtoMessage(ctx, jid, mediaMessage(kind, upload, mimeType, name, caption, preview, validated, quoteID, quoteSender, quoteText))
	if err != nil {
		return sendReceipt{}, err
	}
	if id == "" {
		return sendReceipt{}, errors.New("WhatsApp did not confirm delivery")
	}
	return recordSent(db, store.UpsertMessageParams{ChatJID: chat, MsgID: id, Timestamp: time.Now(), FromMe: true, SenderJID: linked, Text: caption, DisplayText: "Sent " + kind, MediaType: kind, MediaCaption: caption, Filename: name, MimeType: mimeType, DirectPath: upload.DirectPath, MediaKey: upload.MediaKey, FileSHA256: upload.FileSHA256, FileEncSHA256: upload.FileEncSHA256, FileLength: upload.FileLength, QuotedMsgID: quoteID, QuotedSenderJID: quoteSender}, chatKind(jid)), nil
}

var client *app.App
var lock sync.Mutex
var state status
var running bool
var stopLink context.CancelFunc
var stopSync context.CancelFunc
var syncDone chan struct{}

func clearStoreFiles(dir string) {
	if dir == "" {
		return
	}
	for _, name := range []string{"linked", "linked.tmp", "session.db", "session.db-wal", "session.db-shm", "wacli.db", "wacli.db-wal", "wacli.db-shm"} {
		_ = os.Remove(filepath.Join(dir, name))
	}
}

func writeLinkedMarker(dir, owner string) error {
	owner = strings.TrimSpace(owner)
	if dir == "" || owner == "" {
		return nil
	}
	path := filepath.Join(dir, "linked")
	if existing, err := os.ReadFile(path); err == nil && strings.TrimSpace(string(existing)) == owner {
		return nil
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(owner), 0600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func call(r request) (any, error) {
	lock.Lock()
	control := r.Op == "open" || r.Op == "link" || r.Op == "resume" || r.Op == "status" || r.Op == "cancelLink" || r.Op == "unlink"
	if control || client == nil {
		defer lock.Unlock()
	} else {
		lock.Unlock()
	}
	if client == nil {
		if r.Op == "unlink" {
			clearStoreFiles(r.Directory)
			state = status{}
			return true, nil
		}
		if r.Op != "open" {
			return nil, errors.New("WhatsApp is not open")
		}
		if r.DeviceLabel != "" {
			wastore.DeviceProps.Os = new(r.DeviceLabel)
		}
		wa.SetHistorySyncLimits(wa.HistorySyncLimits{Full: true})
		a, err := app.New(app.Options{StoreDir: r.Directory, AllowUnauthed: true, JSON: true})
		if err != nil {
			return nil, err
		}
		if err = a.OpenWA(); err != nil {
			a.Close()
			return nil, err
		}
		client = a
	}
	a := client
	switch r.Op {
	case "open", "status":
		state.Online = a.WA().IsConnected() && a.WA().IsAuthed()
		state.Linked = a.WA().IsAuthed()
		state.Owner = strings.TrimSpace(a.WA().LinkedJID())
		if state.Linked && state.Owner != "" {
			_ = writeLinkedMarker(a.StoreDir(), state.Owner)
		}
		if state.Owner == "" {
			if saved, err := os.ReadFile(filepath.Join(a.StoreDir(), "linked")); err == nil {
				state.Owner = strings.TrimSpace(string(saved))
			}
		}
		if state.Online {
			state.Code = ""
			state.Phase = "online"
		}
		return state, nil
	case "cancelLink":
		if stopLink != nil && !a.WA().IsAuthed() {
			stopLink()
		}
		return true, nil
	case "unlink":
		dir := a.StoreDir()
		if dir == "" {
			dir = r.Directory
		}
		if stopSync != nil {
			stopSync()
		}
		done := syncDone
		if done != nil {
			lock.Unlock()
			<-done
			lock.Lock()
		}
		if client != nil {
			if client.WA().IsAuthed() && client.WA().IsConnected() {
				ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
				_ = client.WA().Logout(ctx)
				cancel()
			} else {
				client.WA().Disconnect()
			}
			client.Close()
			client = nil
		}
		running = false
		stopLink = nil
		stopSync = nil
		syncDone = nil
		state = status{}
		clearStoreFiles(dir)
		return true, nil
	case "link", "resume":
		if running {
			return state, nil
		}
		if r.Op == "resume" && !a.WA().IsAuthed() {
			return state, nil
		}
		if r.Op == "link" {
			if _, err := os.Stat(filepath.Join(a.StoreDir(), "linked")); err == nil {
				return nil, errors.New("This archive already belongs to a linked account")
			}
		}
		if r.Op == "link" && a.WA().IsAuthed() {
			if owner := strings.TrimSpace(a.WA().LinkedJID()); owner != "" {
				_ = writeLinkedMarker(a.StoreDir(), owner)
			}
			return nil, errors.New("Account already linked")
		}
		state = status{Phase: "connecting"}
		running = true
		ctx, cancel := context.WithCancel(context.Background())
		done := make(chan struct{})
		stopSync = cancel
		syncDone = done
		if r.Op == "link" {
			stopLink = cancel
		}
		set := func(phase, code string) { lock.Lock(); state.Phase = phase; state.Code = code; lock.Unlock() }
		go func() {
			defer close(done)
			defer cancel()
			_, err := a.Sync(ctx, app.SyncOptions{Mode: app.SyncModeFollow, PresenceMode: app.SyncPresenceModeQuiet, AutoHistory: true, AllowQR: r.Op == "link", PairPhoneNumber: r.Phone, OnQRCode: func(code string) { set("qr", code) }, OnPairCode: func(code string) { set("code", code) }, AfterConnect: func(context.Context) error {
				return writeLinkedMarker(a.StoreDir(), a.WA().LinkedJID())
			}, RefreshContacts: true, RefreshGroups: true})
			lock.Lock()
			defer lock.Unlock()
			running = false
			stopLink = nil
			stopSync = nil
			syncDone = nil
			state.Code = ""
			state.Phase = "offline"
			if err != nil && ctx.Err() == nil {
				state.Phase = "failed"
			}
		}()
		return state, nil
	case "identities":
		pairs := make([]map[string]any, 0, len(r.Options))
		for _, id := range r.Options {
			jid, err := types.ParseJID(id)
			if err != nil || jid.Server != types.HiddenUserServer {
				continue
			}
			pn := a.WA().ResolveLIDToPN(context.Background(), jid)
			if pn.Server == types.DefaultUserServer {
				pairs = append(pairs, map[string]any{"resolved": true, "input": id, "jid": pn.ToNonAD().String(), "lid": jid.ToNonAD().String()})
			}
		}
		return pairs, nil
	case "search":
		return a.DB().SearchMessagesPage(store.SearchMessagesParams{Query: r.Text, Limit: r.Limit}, r.Message)
	case "context":
		rows, err := a.DB().MessageContext(r.Chat, r.Message, 16, 16)
		for i, j := 0, len(rows)-1; i < j; i, j = i+1, j-1 {
			rows[i], rows[j] = rows[j], rows[i]
		}
		return map[string]any{"messages": rows}, err
	case "chat":
		return a.DB().GetChat(r.Chat)
	case "chats":
		archived := false
		filter := store.ChatListFilter{Query: r.Text, Limit: r.Limit}
		if r.Text == "" {
			filter.Archived = &archived
		}
		if r.Unread {
			filter.Unread = &r.Unread
		}
		chats, err := a.DB().ListChatsFiltered(filter)
		if err != nil || r.Text == "" {
			return chats, err
		}
		matches, err := a.DB().SearchMessages(store.SearchMessagesParams{Query: r.Text, Limit: r.Limit})
		if err != nil {
			return nil, err
		}
		seen := make(map[string]bool)
		for _, chat := range chats {
			seen[chat.JID] = true
		}
		for _, msg := range matches {
			if seen[msg.ChatJID] {
				continue
			}
			seen[msg.ChatJID] = true
			chat, err := a.DB().GetChat(msg.ChatJID)
			if err == nil && (!r.Unread || chat.Unread) {
				chats = append(chats, chat)
			}
		}
		return chats, nil
	case "history", "recent":
		if r.Op == "history" && r.Chat == "" {
			return nil, errors.New("Missing chat")
		}
		if r.Op == "history" {
			return a.DB().ListMessagesPage("list", store.ListMessagesParams{ChatJID: r.Chat, Limit: r.Limit}, "")
		}
		rows, err := a.DB().ListMessages(store.ListMessagesParams{ChatJID: r.Chat, Limit: r.Limit})
		return map[string]any{"messages": rows}, err
	case "media":
		msg, err := a.DB().GetMessage(r.Chat, r.Message)
		if err != nil || msg.DeletedForMe || msg.Revoked || msg.PayloadKind == "viewOnce" {
			return nil, errors.New("Media unavailable")
		}
		info, err := a.DB().GetMediaDownloadInfo(r.Chat, r.Message)
		if err != nil {
			return nil, err
		}
		path, err := a.ResolveMediaOutputPath(info, "")
		if err != nil {
			return nil, err
		}
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if _, hit, err := app.CopyVerifiedMediaCache(ctx, info, path); err != nil || hit {
			return path, err
		}
		if info.DirectPath == "" || len(info.MediaKey) == 0 {
			return nil, errors.New("Media unavailable")
		}
		_, err = wa.DownloadMediaDirectToFile(ctx, info.DirectPath, info.FileEncSHA256, info.FileSHA256, info.MediaKey, info.FileLength, info.MediaType, path)
		if err != nil {
			return nil, err
		}
		return path, a.DB().MarkMediaDownloaded(r.Chat, r.Message, path, time.Now())
	case "archive", "unarchive", "mark-read", "mark-unread", "read", "read-receipts", "send", "forward", "vote", "react":
		jid, err := types.ParseJID(r.Chat)
		if err != nil || jid.IsEmpty() {
			return nil, errors.New("Invalid chat")
		}
		if !a.WA().IsConnected() || !a.WA().IsAuthed() {
			return nil, errors.New("WhatsApp is offline")
		}
		linked := a.WA().LinkedJID()
		if !r.allowsLinkedAccount(linked) {
			return nil, errors.New("The linked WhatsApp account changed")
		}
		timeout := 30 * time.Second
		if r.Op == "send" && r.File != "" {
			timeout = mediaSendTimeout
		}
		ctx, cancel := context.WithTimeout(context.Background(), timeout)
		defer cancel()
		if r.Op == "archive" || r.Op == "unarchive" {
			return true, a.ArchiveChat(ctx, jid, r.Op == "archive")
		}
		if r.Op == "mark-read" || r.Op == "mark-unread" {
			return true, a.MarkChatRead(ctx, jid, r.Op == "mark-read")
		}
		if r.Op == "read" {
			return true, a.MarkChatReadThrough(ctx, jid, r.Message)
		}
		if r.Op == "read-receipts" {
			return readReceipts(ctx, a, jid, r.Message)
		}
		if r.Op == "vote" || r.Op == "react" {
			msg, err := a.DB().GetMessage(r.Chat, r.Message)
			if err != nil {
				return nil, err
			}
			sender, err := types.ParseJID(msg.SenderJID)
			if msg.FromMe {
				sender, err = types.ParseJID(a.WA().LinkedJID())
			}
			if err != nil {
				return nil, err
			}
			if msg.PayloadKind == "viewOnce" || msg.Revoked || msg.DeletedForMe {
				return nil, errors.New("Message unavailable")
			}
			if r.Op == "react" {
				id, err := a.WA().SendReaction(ctx, jid, sender, msg.MsgID, r.Text)
				if err != nil {
					return nil, err
				}
				return id, a.DB().UpsertMessage(store.UpsertMessageParams{ChatJID: r.Chat, MsgID: id, Timestamp: time.Now(), FromMe: true, SenderJID: a.WA().LinkedJID(), ReactionToID: msg.MsgID, ReactionEmoji: r.Text})
			}
			info := types.MessageInfo{MessageSource: types.MessageSource{Chat: jid, Sender: sender, IsFromMe: msg.FromMe, IsGroup: jid.Server == types.GroupServer}, ID: msg.MsgID, Timestamp: msg.Timestamp}
			id, err := a.WA().SendPollVote(ctx, &info, r.Options)
			if err != nil {
				return nil, err
			}
			return id, a.DB().UpsertPollVote(store.PollVote{ChatJID: r.Chat, PollMsgID: msg.MsgID, VoterJID: a.WA().LinkedJID(), VoteMsgID: id, Selected: r.Options, VotedAt: time.Now()})
		}
		if r.Op == "forward" {
			destJID, err := types.ParseJID(r.Destination)
			if err != nil || destJID.IsEmpty() {
				return nil, errors.New("Invalid destination chat")
			}
			msg, err := a.DB().GetMessage(r.Chat, r.Message)
			if err != nil {
				return nil, err
			}
			if msg.PayloadKind == "viewOnce" || msg.Revoked || msg.DeletedForMe {
				return nil, errors.New("Message unavailable")
			}
			if msg.MediaType != "" {
				return nil, errors.New("Forwarding media requires a paired Mac")
			}
			receipt, err := forwardText(ctx, a.WA(), a.DB(), destJID, r.Destination, linked, msg.Text)
			if refused := (notSent{}); errors.As(err, &refused) {
				return nil, refused.error
			}
			return receipt, err
		}
		if r.File != "" {
			receipt, err := sendQuotedMedia(ctx, a.WA(), a.DB(), jid, r.Chat, linked, r.File, r.Mime, r.Text, r.Mentions, r.Quote, r.QuoteSender, r.QuoteText)
			if refused := (notSent{}); errors.As(err, &refused) {
				return nil, refused.error
			}
			return receipt, err
		}
		receipt, err := sendQuotedText(ctx, a.WA(), a.DB(), jid, r.Chat, linked, r.Text, r.Mentions, r.Quote, r.QuoteSender, r.QuoteText)
		if refused := (notSent{}); errors.As(err, &refused) {
			return nil, refused.error
		}
		return receipt, err
	}
	return nil, errors.New("Unknown action")
}

//export BananaMobileWhatsApp
func BananaMobileWhatsApp(input *C.char) *C.char {
	var r request
	err := json.Unmarshal([]byte(C.GoString(input)), &r)
	var data any
	if err == nil {
		data, err = call(r)
	}
	result := map[string]any{"success": err == nil, "data": data}
	if err != nil {
		result["error"] = err.Error()
	}
	bytes, err := json.Marshal(result)
	if err != nil {
		return C.CString(`{"success":false}`)
	}
	return C.CString(string(bytes))
}
func main() {}
