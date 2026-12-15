import json
from pathlib import Path
import sys
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import bench
import llm_repair


class VocabBenchTests(unittest.TestCase):
    def test_corpus_integrity_and_no_distractor_overlap(self):
        corpus = json.loads((HERE / "corpus.json").read_text())
        self.assertGreaterEqual(len(corpus["targets"]), 20)
        self.assertGreaterEqual(len(corpus["targets"]) + len(corpus["distractors"]), 250)
        positives = [u for u in corpus["utterances"] if u["positive"]]
        negatives = [u for u in corpus["utterances"] if not u["positive"]]
        self.assertEqual(len(positives), 12)
        self.assertEqual(len(negatives), 12)

        target_set = {t["term"] for t in corpus["targets"]}
        utter_tokens = {w for u in corpus["utterances"] for w in bench.words(u["text"])}
        for d in corpus["distractors"]:
            self.assertNotIn(d["term"], target_set)
            self.assertTrue(set(bench.words(d["term"])).isdisjoint(utter_tokens))

        for u in positives:
            hyp_words = bench.words(u["text"])
            for expected in u["expected_terms"]:
                self.assertIn(expected, target_set)
                self.assertTrue(bench.contains_lexical_term(hyp_words, expected))
                self.assertTrue(bench.contains_canonical_term(u["text"], expected))

        for u in negatives:
            self.assertEqual(u["expected_terms"], [])
            hyp_words = bench.words(u["text"])
            for target in target_set:
                self.assertFalse(bench.contains_lexical_term(hyp_words, target))

    def test_scoring_wer_entity_recall_and_false_positives(self):
        corpus = {
            "targets": [
                {"term": "Noor Haddad", "category": "person"},
                {"term": "OKR", "category": "acronym"},
                {"term": "CoreML", "category": "technical"},
            ],
            "distractors": [{"term": "Parakeet", "category": "technical"}],
            "utterances": [
                {
                    "id": "p1",
                    "kind": "meeting",
                    "positive": True,
                    "text": "Ask Noor Haddad about OKR and CoreML today.",
                    "expected_terms": ["Noor Haddad", "OKR", "CoreML"],
                },
                {
                    "id": "n1",
                    "kind": "dictation",
                    "positive": False,
                    "text": "Meet nor had a quiet coffee.",
                    "expected_terms": [],
                },
            ],
        }
        rows = [
            {
                "model": "parakeet-post",
                "vocabSize": 3,
                "clip": "p1",
                "text": "Ask Noor Haddad about OKR and core mail today.",
                "decodeSeconds": 0.4,
                "peakBytes": 100 * 1024 * 1024,
                "ctcAppliedCount": 1,
            },
            {
                "model": "parakeet-post",
                "vocabSize": 3,
                "clip": "n1",
                "text": "Meet Noor Haddad coffee.",
                "decodeSeconds": 0.2,
                "peakBytes": 100 * 1024 * 1024,
                "ctcAppliedCount": 0,
            },
        ]
        base_lookup = {
            ("parakeet-post", "p1"): "Ask nor hadad about okr and core mail today.",
            ("parakeet-post", "n1"): "Meet nor had a quiet coffee.",
        }
        summaries = bench.score_observations(corpus, rows, base_lookup)
        self.assertEqual(len(summaries), 1)
        s = summaries[0]
        self.assertEqual(s["targetHitsCanonical"], 2)
        self.assertEqual(s["targetHitsLexical"], 2)
        self.assertEqual(s["targetTotal"], 3)
        self.assertEqual(s["falsePositiveCount"], 1)
        self.assertEqual(s["falsePositives"][0]["term"], "Noor Haddad")
        self.assertEqual(s["ctcAppliedCount"], 1)

    def test_extract_repaired_text_strips_think_and_fences(self):
        raw = "<think>reasoning</think>\n```json\n{\"text\": \"Meet Noor Haddad.\"}\n```"
        self.assertEqual(llm_repair.extract_repaired_text(raw, "fallback"), "Meet Noor Haddad.")
        self.assertEqual(llm_repair.extract_repaired_text("invalid", "fallback"), "fallback")


if __name__ == "__main__":
    unittest.main()
