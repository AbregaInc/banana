import copy
import importlib.util
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools/physical-stress-tests"
sys.path.insert(0, str(TOOLS))
import components


class ScrollTracePlanTests(unittest.TestCase):
    def test_rotates_each_test_target_and_preserves_the_source_plan(self):
        spec = importlib.util.spec_from_file_location("profile_scroll", TOOLS / "profile-scroll.py")
        profile = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(profile)
        original = {"TestConfigurations": [{"TestTargets": [
            {"TestBundlePath": "one.xctest", "EnvironmentVariables": {"SAMPLE": "keep"}},
            {"TestBundlePath": "two.xctest"}
        ]}], "EnvironmentVariables": {"SAMPLE": "outer"}}
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "tests.xctestrun"
            source.write_bytes(plistlib.dumps(original))
            rotated = plistlib.loads(profile.oriented_xctestrun(source, "landscape").read_bytes())
            self.assertEqual(plistlib.loads(source.read_bytes()), original)
            self.assertEqual(rotated["EnvironmentVariables"], original["EnvironmentVariables"])
            targets = rotated["TestConfigurations"][0]["TestTargets"]
            self.assertEqual(targets[0]["EnvironmentVariables"]["SAMPLE"], "keep")
            for target in targets:
                for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
                    self.assertEqual(target[key]["STRESS_ORIENTATION"], "landscape")
            source.write_bytes(plistlib.dumps({"TestConfigurations": []}))
            with self.assertRaisesRegex(ValueError, "no test target"):
                profile.oriented_xctestrun(source, "portrait")


class PhysicalComponentTests(unittest.TestCase):
    def setUp(self):
        policy = json.loads((ROOT / "docs/performance/regression-baseline.json").read_text())
        self.reference = json.loads((ROOT / policy["cases"][0]["reference"]).read_text())
        self.data = copy.deepcopy(self.reference)
        self.data.update(platform="iOS physical device", physicalFootprintMB=140)
        for metric in self.data["metrics"]:
            metric["samplesMS"] = [metric["medianMS"]] * 6 + [metric["p95MS"]]

    def test_complete_workload_and_checksum(self):
        self.assertEqual(components.check_measurements(self.data, self.reference), [])
        self.data["metrics"][-1]["checksum"] += 1
        with self.assertRaisesRegex(ValueError, "Output"):
            components.check_measurements(self.data, self.reference)

    def test_missing_raw_sample_and_missing_footprint(self):
        self.data["physicalFootprintMB"] = 0
        with self.assertRaisesRegex(ValueError, "memory"):
            components.check_measurements(self.data, self.reference)
        self.data["metrics"][0]["samplesMS"].pop()
        with self.assertRaisesRegex(ValueError, "raw"):
            components.check_measurements(self.data, self.reference)

    def test_one_missed_absolute_deadline_fails_the_operation(self):
        metric = self.data["metrics"][0]
        metric["samplesMS"][-1] = metric["p95MS"] = metric["budgetMS"] + 1
        with self.assertRaisesRegex(ValueError, "verdict"):
            components.check_measurements(self.data, self.reference)
        self.data["passed"] = False
        self.assertEqual(components.check_measurements(self.data, self.reference), [metric["name"]])

    def test_idle_requires_requested_screen_and_agreement_with_rates(self):
        data = {"clockTicks": 100, "seconds": 10.2, "observedRoot": True, "budgetRendersPerSecond": 2,
                "rendersPerSecond": {"NotesView": 0, "RootView": 0}, "passed": True}
        self.assertEqual(components.check_redraw(data, "notes"), [])
        with self.assertRaisesRegex(ValueError, "screen"):
            components.check_redraw(data, "mail")
        data["rendersPerSecond"]["RootView"] = 3
        with self.assertRaisesRegex(ValueError, "verdict"):
            components.check_redraw(data, "notes")
        data["passed"] = False
        self.assertEqual(components.check_redraw(data, "notes"), ["idle-redraw.RootView"])


class StationaryPresentationTests(unittest.TestCase):
    def test_dequeues_use_action_time_and_positive_viewport_overlap(self):
        actions = [{"phase": "completion", "began": 1}, {"phase": "read", "began": 2}]
        bounds = [100, 200, 20, 30]
        cells = [{"time": t, "bounds": bounds, "frame": frame} for t, frame in [
            (1.9, [119, 229, 10, 10]), (2, [90, 200, 10, 10]), (2.1, [100, 200, 0, 20])]]
        self.assertEqual(self.stationary.dequeues_by_phase({"actions": actions, "dequeuedCells": cells}), {
            "completion": {"insideViewport": 1, "outsideViewport": 0},
            "read": {"insideViewport": 0, "outsideViewport": 2}})

    def test_deferred_display_work_moving_across_a_read_boundary_is_counted_once(self):
        def row(phase, apply, dequeue, layouts):
            return {"phase": phase, "layouts": layouts, "configurations": apply + dequeue,
                    "configurationsByOrigin": {"modelApply": apply, "dequeue": dequeue, "willDisplay": 0}}
        def sequence(late):
            return [row("reminder-completion", 2, 0 if late else 28, 2 if late else 3),
                    row("read-started-before-tick", 0, 28 if late else 0, 1 if late else 0),
                    row("read-confirming-tick", 0, 0, 0), row("reminder-undo", 4, 32, 3)]
        work = self.stationary.completion_work
        self.assertEqual(work(sequence(True)), work(sequence(False)))
        self.assertEqual(work(sequence(True))["configurations"], 30)
        missing = sequence(True)
        with self.assertRaisesRegex(ValueError, "sequence"):
            work(missing[:1] + missing[2:])
        missing[1]["configurations"] += 1
        with self.assertRaisesRegex(ValueError, "origins"):
            work(missing)

    def test_comparison_identifies_the_actual_edit_and_read_sequence(self):
        edit = {"day": "2026-01-05", "editedID": "meeting", "requestedStart": 1200,
                "timeShiftSeconds": 300, "movedTop": 50}
        actions = [{"phase": "quiet"}, {"phase": "reminder-completion"}, {"phase": "reminder-undo"}]
        report = {"mode": "day", "anchor": "anchor", "manualTap": True, "overlapReadsDelivered": True,
                  "actions": actions, "rescheduleGeometry": edit}
        inputs = self.stationary.comparison_inputs
        same = dict(report, rescheduleGeometry=dict(edit, movedTop=51))
        self.assertEqual(inputs(report), inputs(same))
        for change in ({"anchor": "different"}, {"overlapReadsDelivered": False},
                       {"rescheduleGeometry": dict(edit, editedID="other")}, {"actions": actions[::-1]}):
            self.assertNotEqual(inputs(report), inputs(dict(report, **change)))
        with self.assertRaises(ValueError):
            inputs(dict(report, actions=actions[:1]))
        with self.assertRaises(KeyError):
            inputs(dict(report, mode="week"))

    @classmethod
    def setUpClass(cls):
        try:
            import numpy
        except ImportError:
            raise unittest.SkipTest("recording analysis requires NumPy")
        spec = importlib.util.spec_from_file_location("stationary", TOOLS / "stationary-presentation.py")
        cls.stationary = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.stationary)

    def setUp(self):
        def frame(time, top):
            return {"time": time, "rulerY": top - 540, "scrollY": 540}
        self.phase = "reminder-completion"
        self.contact = [[1.1, 40, 30, 1.102], [1.2, 40, 30, 1.202]]
        self.target = [30, 20, 20, 20]
        self.report = {"actions": [{"phase": "quiet"}, {"phase": self.phase, "began": 1, "actionMS": 400}],
                       "frames": {"quiet": [frame(.9, 100)], self.phase: [
                           frame(1.19, 100), frame(1.21, 100), frame(1.22, 80), frame(1.4, 80)]}}

    def test_rows_use_same_clock_as_real_lift(self):
        row = self.stationary.native_response(self.report, self.phase, self.contact, self.target)
        self.assertEqual(row["firstGeometryAfterLiftMS"], 20)
        self.assertEqual(row["nativeGeometryChangeBoundsMS"], [10, 20])

    def test_native_geometry_preserves_sparse_callbacks_and_pre_lift_changes(self):
        samples = self.report["frames"][self.phase]
        samples[2]["time"] = 1.39
        row = self.stationary.native_response(self.report, self.phase, self.contact, self.target)
        self.assertEqual(row["nativeGeometryChangeBoundsMS"], [10, 190])
        samples[0]["rulerY"] = samples[2]["rulerY"]
        row = self.stationary.native_response(self.report, self.phase, self.contact, self.target)
        self.assertEqual(row["nativeGeometryChangeBoundsMS"], [-300, -10])

    def test_reading_position_keeps_horizontal_motion_and_missing_anchors_distinct(self):
        report = {"actions": [{"phase": name} for name in ("quiet", "move", "completion", "missing")],
                  "frames": {"quiet": [{"x": 20, "y": 50, "rulerY": 40}],
                             "move": [{"x": 25, "y": 50, "rulerY": 40}, {"rulerY": 40}],
                             "completion": [{"x": 20, "y": 49.5, "rulerY": 39}], "missing": []}}
        measured = self.stationary.reading_position(report)
        self.assertEqual(measured["move"]["maxHorizontalPt"], 5)
        self.assertEqual(measured["move"]["maxVerticalPt"], 0)
        self.assertEqual(measured["move"]["missingAnchor"], 1)
        self.assertEqual(measured["completion"]["maxVerticalPt"], .5)
        self.assertEqual(measured["completion"]["maxRulerPt"], 1)
        self.assertIsNone(measured["missing"]["maxHorizontalPt"])

    def test_undo_control_and_restored_row_keep_separate_regions_and_clock_evidence(self):
        reminder, undo = self.target, [85, 160, 30, 20]
        clock = {"window": [120, 200], "pulses": [], "taps": [self.contact] * 2,
                 "reminderFrame": reminder, "undoFrame": undo}
        report = dict(self.report, manualTap=True, tickAndUndoObserved=True, mode="day", summary={})
        common = (1., 1.01)
        def pixels(movie, times, rotation, window, region, row, offset, bounds):
            if region == undo and bounds != common:
                raise ValueError("ambiguous across the full envelope")
            return {"previousMoviePTS": 4., "firstChangedMoviePTS": 4.05}
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            artifacts = [("stationary-calendar-reminder-contact", "clock.json"), ("Screen Recording", "clip.mp4")]
            (folder / "manifest.json").write_text(json.dumps([{"attachments": [
                {"suggestedHumanReadableName": label, "exportedFileName": name} for label, name in artifacts]}]))
            (folder / "clock.json").write_text(json.dumps([clock]))
            (folder / "native.json").write_text(json.dumps(report))
            (folder / "clip.mp4").touch()
            with patch.multiple(self.stationary, native_response=lambda *args: {"up": 3.},
                                reading_position=lambda _: {}, timeline=lambda _: ([], (120, 200)),
                                align=lambda *args: ({}, "", 1., [], {}),
                                transition_bounds=lambda *args: ((0., 2.), common),
                                recorded_response=pixels):
                result = self.stationary.measure(folder, folder / "native.json")
        self.assertEqual(result["status"], "unmeasured")
        restored = result["actions"]["reminder-undo"]
        self.assertEqual(restored["recording"]["regionPoints"], reminder)
        self.assertNotIn("undoControlRecording", restored)
        self.assertIn("undoControlRecordingError", restored)
        self.assertEqual(restored["undoControlRecordingUnderConstantOffset"]["regionPoints"], undo)

    def test_action_boundaries_clip_nested_spans_and_preserve_unattributed_gaps(self):
        native = {"down": 9.95, "up": 10., "firstChangedGeometry": 10.12}
        def event(name, time):
            return {"phase": self.phase, "event": name, "time": time}
        events = [event("modelToggleBegin", 9.99), event("modelToggleEnd", 10.01),
                  event("gridApplyBegin", 10.03), event("gridLayoutBegin", 10.04),
                  event("gridLayoutEnd", 10.08), event("gridApplyEnd", 10.14)]
        row = self.stationary.action_boundaries(events, self.phase, native)
        self.assertEqual(row["modelStartAfterLiftMS"], -10)
        self.assertEqual(row["modelDurationMS"], 20)
        self.assertEqual(row["coveredMS"], 100)
        self.assertEqual(row["outsideMeasuredCallsMS"], 20)
        for malformed in (events[:-1], events[2:], events[::-1], events + events):
            with self.assertRaises(ValueError):
                self.stationary.action_boundaries(malformed, self.phase, native)

    def test_wrong_control_and_wrong_action_cannot_produce_timing(self):
        with self.assertRaisesRegex(ValueError, "contact"):
            self.stationary.native_response(self.report, self.phase, self.contact, [0, 0, 8, 8])
        self.report["actions"][1]["began"] = 3
        with self.assertRaisesRegex(ValueError, "contact"):
            self.stationary.native_response(self.report, self.phase, self.contact, self.target)

    @unittest.skipUnless(importlib.util.find_spec("scipy"), "ruler recording comparison needs SciPy")
    def test_recorded_ruler_keeps_a_jump_and_return(self):
        import numpy as np

        reference = np.random.default_rng(761).integers(0, 255, size=(160, 22), dtype=np.uint8)
        frames = [reference, np.roll(reference, 13, axis=0), np.roll(reference, -8, axis=0), reference]
        result = self.stationary.ruler_position(frames, [1., 1.03, 1.21, 1.62])
        self.assertEqual(result["status"], "measured")
        self.assertEqual([s["verticalShiftPt"] for s in result["samples"]], [0, 13, -8, 0])
        self.assertEqual(result["maxShiftPt"], 13)

    @unittest.skipUnless(importlib.util.find_spec("scipy"), "ruler recording comparison needs SciPy")
    def test_blank_repetitive_and_sparse_recordings_cannot_establish_stability(self):
        import numpy as np

        blank = np.zeros((128, 18), dtype=np.uint8)
        repeating = blank.copy()
        repeating[::8, :] = 240
        noise = np.random.default_rng(9).integers(98, 102, size=blank.shape, dtype=np.uint8)
        for frame in (blank, noise, repeating):
            result = self.stationary.ruler_position([frame] * 3, [.1, .4, .5])
            self.assertEqual(result["status"], "unmeasured")
            self.assertIsNone(result["maxShiftPt"])
        for times in ([.1, .5], [.1, .1, .5]):
            with self.assertRaisesRegex(ValueError, "three ruler frames"):
                self.stationary.ruler_position([blank] * len(times), times)
        with self.assertRaisesRegex(ValueError, "within the window"):
            self.stationary.recorded_ruler(None, [], "", [100, 200], [95, 10, 20, 60], {}, (0, 0))

    def test_settled_ruler_interval_uses_contact_and_geometry_even_without_reminder_pixels(self):
        native = {"down": 10., "firstChangedGeometry": 10.3}
        times = [9.4, 9.84, 9.9, 10.3, 10.45, 10.6]
        self.assertEqual(self.stationary.settled_interval(times, native, (-.1, .1)), (1, 5))
        with self.assertRaisesRegex(ValueError, "one side"):
            self.stationary.settled_interval(times[2:], native, (-.1, .1))

    def test_wrong_geometry_direction_cannot_produce_timing(self):
        for frame in self.report["frames"][self.phase]:
            frame["rulerY"] += 80
        with self.assertRaisesRegex(ValueError, "row change"):
            self.stationary.native_response(self.report, self.phase, self.contact, self.target)

    def test_calibration_preserves_sparse_frame_uncertainty(self):
        times = [20, 20.2, 20.3, 20.5, 20.9]
        observed = {i: t for i, t in enumerate(times[1:])}
        pulses = [(i, t - 10, 0) for i, t in observed.items()]
        (low, high), common = self.stationary.transition_bounds(times, observed, pulses)
        self.assertAlmostEqual(low, 9.6)
        self.assertAlmostEqual(high, 10)
        self.assertAlmostEqual(common[0], 9.9)
        self.assertAlmostEqual(common[1], 10)


if __name__ == "__main__":
    unittest.main()
