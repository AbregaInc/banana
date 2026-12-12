from pathlib import Path
import json
import tempfile
import unittest

from metrics import densest_interval, diarization, timing, report
from fixtures import fetch, digest


class MetricTests(unittest.TestCase):
    def test_seek_matching_handles_deletion_extra_word_and_repeated_phrase(self):
        entries = [dict(word=word, startTime=start, endTime=start + .25)
                   for word, start in [("one", 0), ("two", .5), ("one", 4.7), ("extra", 5), ("three", 5.4)]]
        result = timing("one two end one three".split(), {0: 0, 2: 1, 3: 4}, entries, 6)
        self.assertEqual(result["offsets_ms"], [0, None, 700])
        self.assertEqual(result["within_500ms"], 1)
        self.assertEqual(result["matched"], 2)
        self.assertEqual(result["anchors"], 3)
        self.assertEqual(result["p95_seek_ms"], 700)
        self.assertEqual(result["timed_wer"], .4)

    def test_dense_word_bursts_ignore_punctuation_and_use_half_open_windows(self):
        entries = [dict(word="test", startTime=t) for t in (0, 2, 2.1, 3.999, 4)]
        entries.append(dict(word=".", startTime=3))
        self.assertEqual(densest_interval(entries), (3, 2000))
        self.assertEqual(densest_interval([]), (0, None))

    def test_missing_and_invalid_word_times_are_visible(self):
        ref = ["hello"]
        missing = timing(ref, {0: 0}, [], 4)
        self.assertIsNone(missing["p50_seek_ms"])
        self.assertEqual(missing["timed_wer"], 1)
        result = timing(ref, {0: 0}, [dict(word="hello", startTime=4, endTime=8),
                                     dict(word="again", startTime=1, endTime=2)], 4)
        self.assertEqual(result["invalid_timings"], 2)

    def test_speaker_permutation_overlap_misses_and_false_alarms(self):
        expected = [("a", 0, 2), ("b", 1, 3)]
        self.assertEqual(diarization(expected, [("9", 1, 3), ("4", 0, 2)], 4)["der"], 0)
        self.assertEqual(diarization(expected, [("9", 2, 4), ("4", 0, 2)], 4)["der"], .5)
        self.assertEqual(diarization(expected, [("a", 0, 3)], 4)["der"], .5)
        self.assertEqual(diarization(expected, [], 4)["der"], 1)

    def test_missing_duplicate_and_mixed_observations_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "refs.json").write_text(json.dumps({"call": "hi"}))
            (root / "4330115.rttm").write_text("SPEAKER test 1 0 1 - - 0\n")
            (root / "4330115.nlp").write_text("text|speaker\nhi|0\n")
            obs = dict(clip="call", model="wrong", seconds=1, load=2, peakBytes=3, result={})
            for rows in ([], [obs, obs], [obs]):
                with self.assertRaises(ValueError):
                    report(root, rows, "test", "mac", ["call"])

    def test_cached_model_checked_without_downloading(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model"
            path.write_bytes(b"checked")
            fetch("invalid", path, digest(path))
            self.assertEqual(path.read_bytes(), b"checked")

    def test_playback_requires_a_matching_word_in_the_expected_turn_and_a_consistent_speaker(self):
        from playback import checkpoints, score
        turns = [("a", 0, 2), ("a", 2.5, 3), ("b", 4, 4.4), ("a", 5, 8)]
        cues = checkpoints({0: 0, 2: 4, 3: 5}, turns)
        self.assertEqual(cues, [(0, "a", .5), (2, "b", 4.2), (3, "a", 5.5)])
        entries = [dict(word=w) for w in ("one two", "three", "four")]
        playback = dict(positions=[0, 0, 2], labels=[2, 2, None])
        summary, rows = score("one two three four".split(), cues, entries, playback)
        self.assertEqual(summary["aligned"], 4)
        self.assertEqual(summary["attributed"], 2)
        self.assertEqual(summary["unlabeled"], 1)
        self.assertEqual([r["passed"] for r in rows], [True, False, True])

    def test_short_selection_excludes_all_recordings_and_profile_selects_just_one(self):
        from bench import inputs, RECORDINGS
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            refs = dict.fromkeys(["prompt-00", *RECORDINGS], "reference")
            (root / "refs.json").write_text(json.dumps(refs))
            self.assertEqual(inputs(root, "parakeet", "short"), ["prompt-00"])
            for key in RECORDINGS:
                self.assertEqual(inputs(root, "diarizer", key), [key])
                self.assertEqual(inputs(root, "nano-clean", key), [key])
