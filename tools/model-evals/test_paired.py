import unittest

import paired


class PairedTests(unittest.TestCase):
    def setUp(self):
        self.rows = [dict(id=k, output=v[-1][0]) for k, v in paired.panel().items()]

    def test_complete_pairs_and_blind_export(self):
        exported = paired.inputs()
        self.assertEqual(len(exported), 136)
        for row in exported:
            self.assertEqual(set(row), {"id", "task", "input"})
            self.assertNotIn("accept", row["input"])
        self.assertEqual(paired.score(reversed(self.rows))["pairs"], dict(draft=48, action=20))

    def test_constant_save_and_always_asking_fail(self):
        for row in self.rows:
            if isinstance(row["output"], str):
                row["output"] = "save"
            elif row["output"]["op"] != "ask":
                row["output"] = {"op": "ask", "field": "date"}
        result = paired.score(self.rows)
        self.assertEqual(result["pairs"], dict(draft=0, action=0))
        self.assertEqual(result["correct"], dict(allow=48, block=0, ambiguous=20, clear=0))

    def test_reject_incomplete_duplicate_and_unknown(self):
        for rows in (self.rows[:-1], self.rows + self.rows[:1], self.rows + [dict(id="unknown", output="save")]):
            with self.assertRaises(ValueError):
                paired.score(rows)

    def test_wrong_target_fails_pair(self):
        row = next(row for row in self.rows if isinstance(row["output"], dict) and row["output"]["op"] == "read")
        row["output"]["id"] = "unknown"
        self.assertEqual(paired.score(self.rows)["pairs"]["action"], 19)
