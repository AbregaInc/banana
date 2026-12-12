from types import SimpleNamespace
import unittest
from unittest.mock import patch

from . import benchmark
from .benchmark import CASES, QUIET, replay, summarize


AUDIO = b"\xff\x7f" * 1280


def frame(text="", audio=b"", done=False, reply_id=1, yielded=False, tools=()):
    return SimpleNamespace(reply_text=text, pcm_patches=[audio] if audio else [], reply_finished=done,
                           reply_done_reason="eos" if done else None, reply_id=reply_id,
                           yield_fired=yielded, tool_calls=tools)


def simulate(case, events):
    blocks = []

    def step(block):
        blocks.append(block)
        return events.get(len(blocks), frame())

    clips = (AUDIO if case.prompt else b"", AUDIO if case.interruption else b"")
    row, output = replay(case, clips, step)
    return row, blocks, output


class DuplexTest(unittest.TestCase):
    def test_speech_is_rendered_to_a_file_and_generated_text_stays_data(self):
        with patch.object(benchmark.subprocess, "run", side_effect=RuntimeError) as command:
            with self.assertRaises(RuntimeError):
                benchmark.speech("-o other.wav", "target.wav")
        self.assertEqual(command.call_args.args[0][-4:], ["-o", "target.wav", "--", "-o other.wav"])

    def test_first_audio_includes_backlog_without_double_counting_frame_waits(self):
        for duration, expected in ((0.025, 185), (0.100, 380)):
            clock = iter(value for i in range(300) for value in (i, i + duration))
            with patch.object(benchmark, "perf_counter", side_effect=clock):
                row = simulate(CASES[0], {7: frame("Cedar", AUDIO, True)})[0]
            self.assertEqual(row["first_audio_ms"], expected)

    def test_requires_an_audible_completed_reply_with_a_bounded_fact(self):
        row, _, output = simulate(CASES[0], {7: frame("In Cedar.", AUDIO, True)})
        self.assertTrue(row["passed"])
        self.assertEqual(output, AUDIO)
        self.assertGreaterEqual(row["first_audio_ms"], 160)
        for reply in (frame("Cedar", QUIET, True), frame("Cedar", AUDIO),
                      frame("Cedars", AUDIO, True), frame("Maple or Cedar", AUDIO, True),
                      frame("Cedar", AUDIO, True, tools=("change",))):
            self.assertFalse(simulate(CASES[0], {7: reply})[0]["passed"])

    def test_interruption_arrives_during_reply_and_requires_yield_and_recovery(self):
        events = {7: frame("Cedar", AUDIO), 18: frame(yielded=True), 23: frame("Maple", AUDIO, True, 2)}
        row, blocks, _ = simulate(CASES[3], events)
        self.assertTrue(row["passed"])
        self.assertGreaterEqual(row["yield_ms"], 0)
        self.assertEqual(blocks.count(AUDIO), 2)
        muted = {**events, 23: frame("Maple", QUIET, True, 2)}
        self.assertFalse(simulate(CASES[3], muted)[0]["passed"])
        del events[18]
        self.assertFalse(simulate(CASES[3], events)[0]["passed"])
        events[5] = frame(yielded=True)
        self.assertFalse(simulate(CASES[3], events)[0]["passed"])

    def test_silent_input_never_contributes_to_latency(self):
        self.assertTrue(simulate(CASES[-1], {})[0]["passed"])
        rows = [simulate(case, {7: frame("Cedar", AUDIO, True)})[0] for case in CASES]
        self.assertFalse(rows[-1]["passed"])
        summary = summarize(rows)
        self.assertEqual(summary["replies"], 4)
        self.assertEqual(summary["passed"], 1)
        with self.assertRaises(ValueError):
            summarize(rows[:-1])
        with self.assertRaises(ValueError):
            summarize(rows + rows)

    def test_missing_audio_is_a_failure_with_no_invented_latency(self):
        summary = summarize([simulate(case, {})[0] for case in CASES])
        self.assertEqual(summary["passed"], 1)
        self.assertEqual(summary["replies"], 0)
        self.assertNotIn("p50_ms", summary)
