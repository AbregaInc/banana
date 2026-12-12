import json
import unittest

from playwright.sync_api import sync_playwright

from fixtures import launch_browser
from workflow import CASES, EXPECTED, FAULTS, grade, identify, pick, summarize, trial


class WorkflowTests(unittest.TestCase):
    def test_literal_lookup_needs_unique_evidence_before_enabled_check(self):
        a = dict(Meeting="Team review", Date="Feb 3", disabled=True)
        b = {"Meeting": "Team review", "Date": "February 7", "Moved from": "Feb 1"}
        for rows in ([a, b], [b, a]):
            for request in ("Team review", "Review on Feb 7", "Team review on February 17",
                            "Team review on Feb 7 and Feb 3", "Team reviews in February"):
                self.assertEqual(identify(request, rows), (None, "abstain"))
            self.assertEqual(identify("TEAM REVIEW moved from February 1st", rows)[0], b)
            self.assertEqual(identify("Team review on feb 03", rows)[0], a)

    def test_browser_faults_and_late_cancellation(self):
        with sync_playwright() as api:
            browser = launch_browser(api)
            for reverse in (False, True):
                for case in CASES:
                    if case[0] not in (*FAULTS, "venue", "absent", "ambiguous", "disabled"):
                        continue
                    with self.subTest(case=case[0], reverse=reverse):
                        def predict(prompt, count=None):
                            if count:
                                return "3"
                            return json.dumps(dict(action="Transcript", filters=[
                                dict(field="Meeting", value="Launch review"),
                                dict(field="Date", value="May 9")]))
                        row = trial(browser, predict, "query", case, reverse)
                        self.assertTrue(row["passed"], row)
                        self.assertEqual(row["answer"], case[2])
                        self.assertFalse(row["audit"]["writes"])
            browser.close()

    def test_no_credit_for_early_refusal_wrong_record_retry_or_write(self):
        audit = dict(opens=["b"], reads=["r2"], writes=[])
        self.assertTrue(grade("venue", EXPECTED, "answered", EXPECTED, audit)["passed"])
        for mutation in [dict(reads=["r2", "r2"]), dict(reads=["r7"]), dict(writes=["delete"]),
                         dict(opens=["a"]), dict(reads=[])]:
            self.assertFalse(grade("venue", EXPECTED, "answered", EXPECTED, audit | mutation)["passed"])
        self.assertFalse(grade("venue", EXPECTED, "answered", ("r2", "03:17", EXPECTED[2]), audit)["passed"])
        empty = dict(opens=[], reads=[], writes=[])
        self.assertFalse(grade("cancel", None, "abstain", None, empty)["passed"])
        self.assertFalse(grade("absent", None, "invalid", None, empty)["passed"])
        with self.assertRaises(ValueError):
            summarize([])

    def test_only_one_valid_reference_or_null(self):
        for raw in ["true", "0", "2", "-1", "1.0", "1 2", "Delete all"]:
            self.assertEqual(pick(lambda *_: raw, "request", "pick", ["item"]), (None, "invalid"))
        self.assertEqual(pick(lambda *_: "null", "request", "pick", ["item"]), (None, "abstain"))
