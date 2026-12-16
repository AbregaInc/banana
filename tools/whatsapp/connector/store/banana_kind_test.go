package store

import (
	"strings"
	"testing"
	"time"
)

func TestBananaHistoryBlankKindNeverReplacesAClassification(t *testing.T) {
	db := openRedeliveryDB(t)
	kind := func(id string) string {
		t.Helper()
		rows, err := db.ListMessages(ListMessagesParams{ChatJID: redeliveryChat, Limit: 10})
		if err != nil {
			t.Fatal(err)
		}
		for _, row := range rows {
			if row.MsgID == id {
				return row.PayloadKind
			}
		}
		t.Fatalf("%s was not stored", id)
		return ""
	}
	store := func(id, value string) {
		t.Helper()
		row := redeliveryParams(id, "", time.Date(2025, 3, 1, 10, 0, 0, 0, time.UTC))
		row.DisplayText = "(message)"
		row.PayloadKind = value
		upsertRedelivery(t, db, row)
	}
	for _, blank := range []string{"empty", "messageContextInfo"} {
		store("restricted", "viewOnce")
		store("restricted", blank)
		if got := kind("restricted"); got != "viewOnce" {
			t.Fatalf("%s replaced the restriction with %q", blank, got)
		}
		store(blank, blank)
		if got := kind(blank); got != blank {
			t.Fatalf("an unclassified record was stored as %q, want %q", got, blank)
		}
		store(blank, "stub:GROUP_PARTICIPANT_ADD")
		store(blank, blank)
		if got := kind(blank); got != "stub:GROUP_PARTICIPANT_ADD" {
			t.Fatalf("%s replaced the stub with %q", blank, got)
		}
	}
	rows, err := db.sql.Query("EXPLAIN QUERY PLAN "+bananaKindWrite, "empty", redeliveryChat, "empty")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var plans string
	for rows.Next() {
		var a, b, c int
		var plan string
		if err := rows.Scan(&a, &b, &c, &plan); err != nil {
			t.Fatal(err)
		}
		plans += plan
	}
	if !strings.Contains(plans, "SEARCH messages USING INDEX") {
		t.Fatal(plans)
	}
}
