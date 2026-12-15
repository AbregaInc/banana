package store

import (
	"strings"
	"testing"
	"time"
)

func TestBananaHistoryEditedMessageKeepsItsPlace(t *testing.T) {
	db := openRedeliveryDB(t)
	first := redeliveryParams("first", "Original", time.Unix(1900000100, 0))
	next := redeliveryParams("next", "Next", time.Unix(1900000200, 0))
	edit := first
	edit.Edited, edit.Text, edit.Timestamp = true, "Correction", time.Unix(1900000130, 0)
	replay := first
	replay.Timestamp = time.Unix(1900000300, 0)
	for _, p := range []UpsertMessageParams{first, next, edit, replay} {
		if err := db.UpsertChat(p.ChatJID, "group", "Group", p.Timestamp); err != nil {
			t.Fatal(err)
		}
		if err := db.UpsertMessage(p); err != nil {
			t.Fatal(err)
		}
	}
	msg, err := db.GetMessage(first.ChatJID, first.MsgID)
	if err != nil || !msg.Timestamp.Equal(first.Timestamp) || !msg.Edited || msg.Text != "Correction" {
		t.Fatalf("unexpected edited row %+v %v", msg, err)
	}
	last, err := db.GetLatestMessageInfo(first.ChatJID)
	if err != nil || last.MsgID != next.MsgID {
		t.Fatalf("wrong tail %+v %v", last, err)
	}
	var stamp int64
	if err := db.sql.QueryRow("SELECT last_message_ts FROM chats WHERE jid=?", first.ChatJID).Scan(&stamp); err != nil || stamp != next.Timestamp.Unix() {
		t.Fatalf("wrong inbox date %d %v", stamp, err)
	}
	var a, b, c int
	var plan string
	if err := db.sql.QueryRow("EXPLAIN QUERY PLAN SELECT max(ts) FROM messages WHERE chat_jid=? AND deleted_for_me=0", first.ChatJID).Scan(&a, &b, &c, &plan); err != nil || !strings.Contains(plan, "idx_messages_chat_ts") {
		t.Fatalf("unexpected tail plan %s %v", plan, err)
	}
}

func TestBananaHistoryRepairsPreviouslyDisplacedEditsWithoutDesktop(t *testing.T) {
	db := openRedeliveryDB(t)
	message := redeliveryParams("imported", "Revised", time.Unix(1900000300, 0))
	message.Edited = true
	if err := db.UpsertMessage(message); err != nil {
		t.Fatal(err)
	}
	if _, err := db.sql.Exec("DROP TRIGGER banana_edit_order_v1"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.sql.Exec("UPDATE messages SET edited_ts=ts-180 WHERE chat_jid=? AND msg_id=?", message.ChatJID, message.MsgID); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		if err := db.installBananaEditOrdering(); err != nil {
			t.Fatal(err)
		}
	}
	got, err := db.GetMessage(message.ChatJID, message.MsgID)
	if err != nil || got.Timestamp.Unix() != message.Timestamp.Unix()-180 || got.Text != message.Text {
		t.Fatalf("wrong repair %+v %v", got, err)
	}
}
