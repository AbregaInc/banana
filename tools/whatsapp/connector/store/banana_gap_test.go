package store

import (
	"strings"
	"testing"
)

func TestBananaHistoryGapUsesChatIndex(t *testing.T) {
	d := openRedeliveryDB(t)
	rows, err := d.sql.Query("EXPLAIN QUERY PLAN "+bananaGapSQL, "chat", 0, 0)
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
