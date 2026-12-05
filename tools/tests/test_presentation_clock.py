import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
from unittest.mock import patch
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "physical-stress-tests"))
from presentation_clock import current_sequence
import presentation_clock


class PresentationClockTests(unittest.TestCase):
    def test_mail_opening_sentence_must_appear_in_its_body_row_after_the_read(self):
        script = Path(__file__).resolve().parents[1] / "physical-stress-tests/mail-presentation.py"
        spec = importlib.util.spec_from_file_location("mail_presentation", script)
        mail = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mail)
        reader = [0, 32, 360, 600]
        paragraph = [16, 160, 320, 48]
        audit = {"down": 9.97, "up": 10, "selected": 10.02, "diskReads": [{"began": 10.03, "ended": 10.11, "blocks": 1200, "preparedHit": 0}],
                 "window": [360, 640], "readerRect": reader, "pulses": []}
        attachments = [{"suggestedHumanReadableName": name, "exportedFileName": path} for name, path in
                       [("Mail touch and recording clock", "clock.json"), ("Screen Recording", "movie.mov")]]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "manifest.json").write_text(json.dumps([{"attachments": attachments}]))
            (root / "movie.mov").touch()
            for rect, preview, body, expected in [(None, True, True, "unmeasured"),
                                                  (paragraph, True, False, "unmeasured"),
                                                  (paragraph, True, True, "bounded"),
                                                  (paragraph, False, True, "measured")]:
                with self.subTest(row=rect, preview=preview, body=body):
                    row = {"firstParagraphRect": rect} if rect else {}
                    (root / "clock.json").write_text(json.dumps([{**audit, **row}]))

                    def frames(*args, rect, paragraph_only=False, **kwargs):
                        if paragraph_only:
                            self.assertEqual(rect, paragraph)
                            self.assertEqual(kwargs["through"], 10.20)
                            return [{"recordingSeconds": 10.04, "openingParagraph": preview},
                                    {"recordingSeconds": 10.17, "openingParagraph": False},
                                    {"recordingSeconds": 10.20, "openingParagraph": body}]
                        self.assertEqual(rect, reader)
                        return [{"recordingSeconds": 10.04, "readable": False, "openingParagraph": True},
                                {"recordingSeconds": 10.20, "readable": True, "openingParagraph": True}]

                    with patch.object(mail, "timeline", return_value=([9.5, 10, 10.2], 0)), \
                         patch.object(mail, "align", return_value=({}, "", 0, [0], {0: 0})), \
                         patch.object(mail, "transition_bounds", return_value=((0, 0), (0, 0))), \
                         patch.object(mail, "readable_frames", side_effect=frames):
                        result = mail.measure(root)
                        if expected == "measured":
                            clock = root / "clock.json"
                            clock.write_text(json.dumps([{**audit, **row, "bodyPublished": 10.15}]))
                            opening = mail.measure(root)["openingParagraph"]
                            self.assertEqual(opening["presentationAfterLiftBoundsMS"], [150, 200])
                            self.assertEqual(opening["lowerBoundSource"], "first native body publication")
                            clock.write_text(json.dumps([{**audit, **row, "bodyPublished": 10.09}]))
                            with self.assertRaisesRegex(ValueError, "publication precedes"):
                                mail.measure(root)
                    self.assertEqual(result["openingParagraph"]["status"], expected)
                    self.assertEqual(result["diskOpeningBudget"],
                                     "fail" if expected in ("measured", "bounded") else "unmeasured")
                    self.assertEqual(result["presentationAfterLiftBoundsMS"], [110, 200])
                    if expected == "measured":
                        self.assertEqual(result["openingParagraph"]["presentationAfterLiftBoundsMS"], [110, 200])
                    if expected == "bounded":
                        self.assertEqual(result["openingParagraph"]["presentationAfterLiftBoundsMS"], [110, 200])

                    if expected in ("measured", "bounded"):
                        split = result["openingParagraph"]["diskToParagraph"]
                        self.assertEqual(split["readEndToPresentationBoundsMS"], [0, 90])
                        self.assertEqual(split["diskReadMS"], 80)
                        self.assertEqual(split["selectionToReadMS"], 10)
            read = dict(audit["diskReads"][0], storeReturned=10.08)
            confirmed = {"status": "measured", "diskToParagraph": {"status": "bounded", "blocks": 1200}}
            for interval, verdict in [([42, 100], "pass"), ([42, 100.001], "inconclusive"),
                                      ([100.001, 150], "fail"), ([100, 90], "unmeasured"),
                                      ([0, float("nan")], "unmeasured")]:
                self.assertEqual(mail.opening_budget(confirmed, interval), verdict)
            self.assertEqual(mail.opening_budget({"status": "measured"}, [42, 80]), "unmeasured")
            short = {"status": "measured", "diskToParagraph": {"status": "bounded", "blocks": 1}}
            self.assertEqual(mail.opening_budget(short, [42, 80]), "unmeasured")
            split = mail.disk_to_paragraph(dict(audit, diskReads=[read]), 10.2, 0, (0, 0), None)
            self.assertEqual(split["readStartToStoreReturnMS"], 50)
            self.assertEqual(split["storeReturnToMainActorMS"], 30)
            with self.assertRaises(ValueError):
                mail.disk_to_paragraph(dict(audit, diskReads=[dict(read, storeReturned=11)]), 10.2, 0, (0, 0), None)
            marked = dict(audit, bodyPublished=10.12, readerAppeared=10.14, firstObservedCommitAfterAppearance=10.16)
            split = mail.disk_to_paragraph(marked, 10.2, 0, (0, 0), None)
            self.assertEqual(split["nativeReaderStagesMS"], {
                "availableBodyToPublication": 10, "publicationToReaderAppearance": 20,
                "readerAppearanceToObservedCommit": 20, "liftToObservedCommit": 160})
            marked["readerAppeared"] = 10.10
            self.assertNotIn("nativeReaderStagesMS", mail.disk_to_paragraph(marked, 10.2, 0, (0, 0), None))
            partial = dict(audit["diskReads"][0], preparedHit=1, openingReady=10.05, openingBlocks=256, ended=10.30)
            split = mail.disk_to_paragraph(dict(audit, diskReads=[partial]), 10.2, 0, (0, 0), None)
            self.assertEqual(split["openingReadyToPresentationBoundsMS"], [0, 150])
            self.assertEqual(split["readEndToObservedFrameMS"], -100)
            with self.assertRaises(ValueError):
                mail.readable_body_time(dict(partial, preparedHit=0))
            for reads in ([], [{"ended": 10.11}], audit["diskReads"] * 2, [dict(audit["diskReads"][0], began=10.01)]):
                self.assertEqual(mail.disk_to_paragraph(dict(audit, diskReads=reads), 10.2, 0,
                                                        (0, 0), None)["status"], "unmeasured")

    @unittest.skipUnless(shutil.which("ffmpeg"), "needs ffmpeg")
    def test_repeated_mail_pixels_keep_each_timestamp_and_transcribe_once(self):
        script = Path(__file__).resolve().parents[1] / "physical-stress-tests/mail-presentation.py"
        spec = importlib.util.spec_from_file_location("mail_presentation", script)
        mail = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mail)
        with tempfile.TemporaryDirectory() as folder:
            movie = Path(folder) / "still.mov"
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                            "color=s=160x120:r=10:d=0.5", "-c:v", "mpeg4", movie], check=True)
            with patch.object(mail, "capture", return_value=b"") as ocr:
                rows = mail.readable_frames(movie, "", 0, 1)
            self.assertEqual([r["recordingSeconds"] for r in rows], [0, .1, .2, .3, .4])
            self.assertEqual(ocr.call_count, 1)

    def test_upright_landscape_content_in_a_portrait_raster(self):
        probe = b'{"streams":[{"width":768,"height":1024}],"frames":[]}'
        audit = {"window": [1024, 768], "pulses": [[code, code + 10, code + 10] for code in range(4)]}
        markers = {code: code + 2 for code in range(4)}
        with patch.object(presentation_clock, "capture", return_value=probe), \
             patch.object(presentation_clock, "decode_clock", side_effect=lambda m, a, t, r: markers if r == "" else {}):
            _, orientation, offset, _, _ = presentation_clock.align("fixture.mp4", audit)
        self.assertEqual(orientation, "")
        self.assertEqual(offset, -8)

    @unittest.skipUnless(shutil.which("ffmpeg"), "needs ffmpeg")
    def test_mail_ocr_preserves_a_recordings_nonzero_stream_start(self):
        script = Path(__file__).resolve().parents[1] / "physical-stress-tests/mail-presentation.py"
        spec = importlib.util.spec_from_file_location("mail_presentation", script)
        mail = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mail)
        with tempfile.TemporaryDirectory() as folder:
            movie = Path(folder) / "latched.mov"
            subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                            "-i", "color=size=160x120:rate=10:duration=0.5", "-c:v", "mpeg4",
                            "-output_ts_offset", "2", movie], check=True)
            self.assertFalse(mail.has_opening_paragraph("Section 1. Section 2."))
            self.assertFalse(mail.has_opening_paragraph("Section 10. The team reviewed the calendar and travel arrangements."))
            with patch.object(mail, "capture", return_value=b"Section 1. The team reviewed the calendar\nand travel arrangements. Section 2"):
                frames = mail.readable_frames(movie, "", 1.9, 2.15)
        self.assertEqual([frame["recordingSeconds"] for frame in frames], [2.0])
        self.assertTrue(frames[0]["openingParagraph"])

    def test_previous_process_last_screen_can_precede_the_calibration(self):
        self.assertEqual(current_sequence([(7, 0), (0, 4), (1, 5), (2, 6), (3, 7), (7, 8)]),
                         {0: 4, 1: 5, 2: 6, 3: 7, 7: 8})

    def test_insufficient_transitions_cannot_align_the_recording(self):
        self.assertEqual(current_sequence([(0, 2), (1, 3), (3, 4), (5, 5)]), {})

    def test_two_complete_sequences_are_ambiguous(self):
        with self.assertRaises(ValueError):
            current_sequence([(code, timestamp) for timestamp, code in enumerate([0, 1, 2, 3] * 2)])

    def test_inconsistent_marker_intervals_do_not_produce_a_common_offset(self):
        times = [0, .1, .2, .3, .4, 2, 2.1]
        observed = {0: .1, 1: .2, 2: .4, 3: 2.1}
        pulses = [(code, target, target) for code, target in enumerate([10, 10.2, 10.4, 11.1])]
        envelope, common = presentation_clock.transition_bounds(times, observed, pulses)
        self.assertGreater(envelope[1] - envelope[0], 1)
        self.assertIsNone(common)


if __name__ == "__main__":
    unittest.main()
