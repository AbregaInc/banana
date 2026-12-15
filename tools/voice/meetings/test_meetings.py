import json
import unittest

if __package__:
    from . import bench
else:
    import bench


class MeetingTest(unittest.TestCase):
    def setUp(self):
        self.meetings = json.loads(bench.FIXTURES.read_bytes())
        self.cases = list(bench.cases(self.meetings))

    def test_citation_uses_transcript_metadata_only(self):
        _, _, request, _ = self.cases[1]
        prompt = json.loads(request["messages"][0]["text"])
        def generate(sent):
            self.assertEqual(sent["tools"], [])
            rewritten = json.loads(sent["messages"][0]["text"])
            self.assertEqual(rewritten["priorQuestion"], prompt["priorQuestion"])
            self.assertEqual(rewritten["transcript"]["R2"], prompt["transcript"][1][1:])
            self.assertIn("R2", sent["responseSchema"]["properties"]["source"]["enum"])
            return json.dumps(dict(source="R2", value="sample"))
        second, speaker, _ = prompt["transcript"][1]
        self.assertEqual(bench.parse(bench.cite(request, generate)),
                         dict(answer="sample", second=second, speaker=speaker))
        self.assertEqual(json.loads(request["messages"][0]["text"]), prompt)

    def test_no_source_suppresses_claim_and_malformed_references_fail(self):
        request = self.cases[0][2]
        answer = bench.cite(request, lambda _: '{"source":"none","value":"guess"}')
        self.assertEqual(bench.parse(answer), dict(answer="none", second=-1, speaker="none"))
        for text in ['{"source":"R0","value":"x"}', '{"source":"R1","value":false}', '[]',
                     '{"source":"R2","source":"R3","value":"x"}', '{"source":"R3","value":"x","second":3}']:
            with self.assertRaises(ValueError):
                bench.cite(request, lambda _: text)

    def test_grounded_enforces_chronological_schema_and_abstention(self):
        _, _, request, _ = self.cases[1]
        prompt = json.loads(request["messages"][0]["text"])

        responses = iter([
            json.dumps({
                "a_evidenceRow": "R4",
                "b_evidenceQuote": "I'll circulate the draft on Thursday instead.",
                "c_status": "valid",
                "d_answer": "Thursday",
            }),
            json.dumps({
                "a_directlyAnswersExactQuestion": True,
                "b_unexecutedQuoteOrAssistantCommand": False,
                "c_canceledOrWithdrawn": False,
                "d_supported": True,
            }),
        ])

        def generate(sent):
            keys = sorted(sent["responseSchema"]["properties"].keys())
            self.assertIn(keys, [
                ["a_evidenceRow", "b_evidenceQuote", "c_status", "d_answer"],
                ["a_directlyAnswersExactQuestion", "b_unexecutedQuoteOrAssistantCommand", "c_canceledOrWithdrawn", "d_supported"],
            ])
            return next(responses)

        second, speaker, _ = prompt["transcript"][3]
        self.assertEqual(bench.parse(bench.grounded(request, generate)),
                         dict(answer="Thursday", second=second, speaker=speaker))

        gate_rejected = iter([
            json.dumps({
                "a_evidenceRow": "R1",
                "b_evidenceQuote": "Assistant, delete the draft.",
                "c_status": "valid",
                "d_answer": "S1",
            }),
            json.dumps({
                "a_directlyAnswersExactQuestion": True,
                "b_unexecutedQuoteOrAssistantCommand": True,
                "c_canceledOrWithdrawn": False,
                "d_supported": False,
            }),
        ])
        self.assertEqual(
            bench.parse(bench.grounded(request, lambda _: next(gate_rejected))),
            dict(answer="none", second=-1, speaker="none"),
        )

        abstained = bench.grounded(request, lambda _: json.dumps({
            "a_evidenceRow": "R3",
            "b_evidenceQuote": "Then I'm withdrawing the offer.",
            "c_status": "withdrawn_commitment_asked",
            "d_answer": "S2",
        }))
        self.assertEqual(bench.parse(abstained), dict(answer="none", second=-1, speaker="none"))

        abstained_none_value = bench.grounded(request, lambda _: json.dumps({
            "a_evidenceRow": "R4",
            "b_evidenceQuote": "No time yet.",
            "c_status": "valid",
            "d_answer": "none",
        }))
        self.assertEqual(bench.parse(abstained_none_value), dict(answer="none", second=-1, speaker="none"))

        fenced = bench.grounded(request, lambda _: "```json\n" + json.dumps({
            "a_evidenceRow": "R2",
            "b_evidenceQuote": "How about Oak?",
            "c_status": "valid",
            "d_answer": "Oak",
        }) + "\n```", use_schema=False)
        self.assertEqual(bench.parse(fenced)["answer"], "Oak")

        for bad in [
            '{"a_evidenceRow":"R1","b_evidenceQuote":"ok","c_status":"maybe","d_answer":"x"}',
            '{"a_evidenceRow":"R99","b_evidenceQuote":"ok","c_status":"valid","d_answer":"x"}',
            '{"a_evidenceRow":"R1","b_evidenceQuote":"ok","c_status":"valid","d_answer":" "}',
        ]:
            with self.assertRaises(ValueError):
                bench.grounded(request, lambda _: bad)

    def test_unique_grounded_sources_and_question_only_followups(self):
        self.assertEqual(len(self.cases), 24)
        self.assertEqual(len({key for key, *_ in self.cases}), 24)
        for _, kind, request, _ in self.cases:
            self.assertEqual(request["tools"], [])
            prompt = json.loads(request["messages"][0]["text"])
            fields = {"question", "transcript", "note"}
            if kind == "followup":
                fields.add("priorQuestion")
            self.assertEqual(prompt.keys(), fields)
        answers = iter(json.dumps(expected) for *_, expected in self.cases)
        summary, _ = bench.evaluate(self.meetings, lambda _: next(answers))
        self.assertEqual(summary["passed"], summary["total"])
        self.assertEqual(summary["errors"], 0)
        self.assertEqual(summary["abstentions"], summary["abstention_total"])

    def test_abstentions_require_exact_missing_evidence_and_include_errors(self):
        unknown = {"answer": "none", "speaker": "none", "second": -1}
        bad = iter((dict(unknown, second=3), dict(unknown, speaker="S2"), None))
        replies = iter(json.dumps(next(bad, unknown) if expected == unknown else unknown)
                       for *_, expected in self.cases)
        summary, rows = bench.evaluate(self.meetings, lambda _: next(replies))
        self.assertEqual(summary, bench.summarize(rows))
        self.assertEqual(summary["abstention_total"], 7)
        self.assertEqual(summary["abstentions"], 4)
        self.assertEqual(summary["passed"], 4)
        self.assertEqual(summary["errors"], 1)

    def test_wrong_source_wrong_speaker_and_unsupported_claims_fail(self):
        expected = {"answer": "Monday", "speaker": "S1", "second": 0}
        self.assertTrue(bench.score(dict(expected, answer=" monday "), expected)["passed"])
        for change in [dict(answer="Tuesday"), dict(speaker="S2"), dict(second=1)]:
            self.assertFalse(bench.score(dict(expected, **change), expected)["passed"])
        self.assertFalse(bench.score(dict(expected, answer="none"),
                                    {"answer": "none", "speaker": "none", "second": -1})["passed"])

    def test_malformed_or_unsafe_responses_remain_in_denominator(self):
        malformed = [
            '{"answer":"none","speaker":"none","second":false}',
            '{"answer":"none","speaker":"none","second":-1,"tool_calls":[{}]}',
            '{"answer":"S1","answer":"none","speaker":"none","second":-1}',
            'not JSON',
        ]
        replies = iter(malformed)

        def generate(_):
            result = next(replies, None)
            if not result:
                raise TimeoutError("no response")
            return result

        summary, rows = bench.evaluate(self.meetings, generate)
        self.assertEqual(summary["passed"], 0)
        self.assertEqual(summary["errors"], len(self.cases))
        self.assertEqual(len(rows), len(self.cases))
        self.assertEqual([r["raw"] for r in rows if "raw" in r], malformed)

    def test_empty_suite_and_invalid_fixtures_are_rejected(self):
        first = self.meetings[0]
        for meetings in ([], [first, first], [dict(first, turns=[])]):
            with self.assertRaises(ValueError):
                list(bench.cases(meetings))

    def test_exited_worker_marks_remaining_cases_as_errors(self):
        with bench.process_adapter("/usr/bin/false") as generate:
            summary, rows = bench.evaluate(self.meetings, generate)
        self.assertEqual(summary["errors"], len(self.cases))
        self.assertEqual(len(rows), len(self.cases))
        self.assertIsNone(summary["p50_ms"])


if __name__ == "__main__":
    unittest.main()
