import json
import sqlite3
import unittest

from ai_health import ROOT, clean, completed, query


class HealthTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.row_factory = sqlite3.Row
        self.db.executescript((ROOT / "Service/migrations/0008_diagnostics.sql").read_text())
        self.sql = query("2026-12-19", "2026-12-26")

    def test_plan(self):
        details = [r["detail"] for r in self.db.execute("EXPLAIN QUERY PLAN " + self.sql)]
        self.assertTrue(any("diagnostics_received" in line for line in details), details)

    def test_buckets_and_privacy(self):
        for i, (day, count, duration) in enumerate([(18, 8, "lt10"), (19, 3, "5000-14999"), (25, 2, "unknown"), (26, 5, "lt10")]):
            payload = dict(count=count, duration=duration, chip="private", operation="load",
                           outcome="success", transcript="private", ttft="unknown")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch(?)*1000,'performance',
                NULL,'mac','beta','private',NULL,?)""", (str(i), f"2026-12-{day}", json.dumps(payload)))
        row, = map(clean, self.db.execute(self.sql))
        self.assertEqual((row["events"], row["timed"], row["slow"], row["first"]), (5, 3, 3, 0))
        self.assertNotIn("private", json.dumps(row))

    def test_empty(self):
        self.assertEqual(list(self.db.execute(self.sql)), [])

    def test_keyboard_attempts_and_later_placement_are_separate(self):
        for i, (stage, outcome) in enumerate([
                ("dictationStop", "success"), ("dictationInsert", "reviewRequired"),
                ("dictationRetryInsert", "success"),
                ("dictationPlace", "success"), ("dictationInsert", "unavailable")]):
            payload = dict(count=1, duration="100-499", operation=stage, outcome=outcome,
                           name="inApp", transcript="PRIVATE_MARKER")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch('2026-12-20')*1000,'performance',
                NULL,'iphone','dev','1.1 (101)',NULL,?)""", (str(i), json.dumps(payload)))
        rows = list(map(clean, self.db.execute(self.sql)))
        self.assertEqual(len(rows), 5)
        self.assertNotIn("PRIVATE_MARKER", json.dumps(rows))
        self.assertTrue(all(row['source'] == 'inApp' and row['stage'] != 'other' for row in rows))
        self.assertEqual({row['stage'] for row in rows if completed(row['stage'], row['outcome'])},
                         {'dictationStop', 'dictationRetryInsert', 'dictationPlace'})

    def test_latency_histogram_distinguishes_buffered_streaming_and_unknown(self):
        for i, (count, first, duration) in enumerate([(1, "buffered", "lt10"), (10, "100-499", "1000-4999"), (2, "missing", "unknown")]):
            payload = dict(count=count, operation="inference", name="private", outcome="success", engine="mlx-serve",
                           memory="8-15", duration=duration, chip="A17", chipClass="pro", ttft=first, decode="50-99")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch('2026-12-20')*1000,'performance',
                NULL,'iphone','dev','1.1 (101)',NULL,?)""", (str(i), json.dumps(payload)))
        row, = map(clean, self.db.execute(self.sql))
        self.assertEqual((row["hardware"], row["source"], row["version"]), ("A17 pro", "other", "1.1 (101)"))
        self.assertEqual((row["buffered"], row["first"], row["decoded"], row["events"]), (1, 10, 13, 13))
        self.assertEqual(row["histogram"], [1, 0, 0, 0, 0, 10, 0, 0, 0])
        self.assertEqual(sum(row["histogram"]), row["timed"])

    def test_duration_and_count_bounds(self):
        for i, count in enumerate([0, -1, 10001, 1.2, "1", 10000]):
            payload = dict(count=count, operation="dictationStop", name="inApp", outcome="empty", duration="5000-14999")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch('2026-12-20')*1000,'performance',
                NULL,'ipad','testflight','1.1.0 (101)',NULL,?)""", (str(i), json.dumps(payload)))
        row, = map(clean, self.db.execute(self.sql))
        self.assertEqual((row["batches"], row["events"], row["stage"], row["slow"]), (1, 10000, "dictationStop", 10000))
        self.assertEqual(row["source"], "inApp")

    def test_completion_timings_include_valid_responses_only_for_their_stage(self):
        for outcome in ("drafted", "questions", "note", "needsOwner", "noReply"):
            self.assertTrue(completed("mailReply", outcome))
            self.assertFalse(completed("inference", outcome))
        self.assertTrue(completed("assistantSubmit", "accepted"))
        self.assertTrue(completed("meetingAnswer", "abstained"))
        self.assertFalse(completed("mailReply", "failure"))
        self.assertFalse(completed("overnightPass", "memoryDeferred"))
        self.assertFalse(completed("assistantSubmit", "blocked"))
        self.assertFalse(completed("assistantSubmit", "reviewRequired"))
        self.assertFalse(completed("voiceDelivery", "reviewRequired"))

    def test_composer_views_keep_drafts_separate(self):
        for kind in ("Draft", "Note", "Questions", "NoReply"):
            payload = dict(count=1, operation="mailComposer", outcome="overnight" + kind + "Shown")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch('2026-12-20')*1000,'performance',
                NULL,'mac','direct','1.1.0 (101)',NULL,?)""", (kind, json.dumps(payload)))
        rows = list(map(clean, self.db.execute(self.sql)))
        self.assertEqual(len({row["outcome"] for row in rows}), 4)
        self.assertEqual(sum(r["events"] for r in rows if r["outcome"] == "overnightDraftShown"), 1)

    def test_transfer_setup_and_fallback_are_distinct(self):
        stages = [("dictationInstall", "success"), ("dictationSetup", "failure"), ("dictationFallback", "success")]
        for index, (stage, outcome) in enumerate(stages):
            payload = dict(count=1, operation=stage, outcome=outcome, name="inApp", duration="1000-4999")
            self.db.execute("""INSERT INTO diagnostics VALUES (?,unixepoch('2026-12-20')*1000,'performance',
                NULL,'iphone','dev','1.1 (101)',NULL,?)""", (str(index), json.dumps(payload)))
        rows = list(map(clean, self.db.execute(self.sql)))
        self.assertEqual({(r["stage"], r["outcome"]) for r in rows}, set(stages))
        self.assertEqual(sum(r["completed"] for r in rows), 2)

    def test_invalid_dates_are_not_executable(self):
        for start in ["2026-12-20' OR 1=1", "2026-12-26", "not a date"]:
            with self.assertRaises(ValueError):
                query(start, "2026-12-26")
