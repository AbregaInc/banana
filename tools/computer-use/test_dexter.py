from importlib.util import find_spec
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import dexter


class CoordinateTests(unittest.TestCase):
    def test_pixel_bounds_and_rounding(self):
        self.assertEqual(dexter._point(1, 0), [1279, 0])
        self.assertEqual(dexter._point(0.376, 0.9999), [481, 799])


@unittest.skipUnless(find_spec("dexter_server"), "Requires the pinned Dexter evaluation environment")
class PredictionTests(unittest.TestCase):
    def setUp(self):
        from PIL import Image
        from dexter_server.runner import ServerConfig

        self.image = Image.new("RGB", dexter.SIZE, "white")
        self.config = ServerConfig(n_history_cursor_states=60, input_frame_stride_ms=200, chunk_size=4,
                                   history_stride=1, action_offset=2, control_hz=30, action_dim=5, click_hold_ms=50)
        self.runner = SimpleNamespace(checkpoint=self.config, run=Mock())

    def prediction(self, rows=(), status=(1., 0., 0.)):
        import numpy as np
        from dexter_server.runner import FireResult

        rest = [[0.25, 0.75, 0, 0, 0]] * (self.config.chunk_size - len(rows))
        return FireResult(np.array([*rows, *rest], dtype=float), (0.95, 0.05), status)

    def predict(self):
        return dexter._predict(self.runner, self.image, "Click the item")

    def test_first_press_uses_predicted_row_and_frozen_frame(self):
        self.runner.run.side_effect = [
            self.prediction([[0, 0, 0.5, 0, 0]]),
            self.prediction([[0.75, 0.125, 1, 0, 0], [0.9, 0.9, 1, 0, 0]]),
        ]
        result = self.predict()
        self.assertEqual(result["point"], [960, 100])
        self.assertEqual(json.loads(result["raw"])["reason"], "left_down")
        first, second = [call.args[0] for call in self.runner.run.call_args_list]
        self.assertEqual(first.states, [[0.5, 0.5, 0., 0., 0.]] * 60)
        self.assertEqual(first.jpegs, second.jpegs)
        self.assertEqual(len(set(first.jpegs)), 1)
        self.assertEqual(second.states[-1], [0.25, 0.75, 0., 0., 0.])
        self.assertAlmostEqual(second.times[-1], 4 / 30)
        self.assertEqual(first.task, "Device: pc. Screen: 1280x800. Task: Click the item")

    def test_no_press_after_ten_chunks_returns_no_point_even_with_pointer_head(self):
        self.runner.run.return_value = self.prediction()
        result = self.predict()
        self.assertIsNone(result["point"])
        self.assertEqual(json.loads(result["raw"])["reason"], "limit")
        self.assertEqual(self.runner.run.call_count, 10)

    def test_terminal_signals_and_other_gestures_end_without_click(self):
        for prediction, reason in [
            (self.prediction(status=(0., 1., 0.)), "complete"),
            (self.prediction(status=(0., 0., 1.)), "impossible"),
            (self.prediction([[0.2, 0.4, 0, 1, 0], [0.5, 0.5, 1, 0, 0]]), "other_gesture"),
            (self.prediction([[0.2, 0.4, 0, 0, -0.5]]), "other_gesture"),
        ]:
            with self.subTest(reason=reason):
                self.runner.run.return_value = prediction
                result = self.predict()
                self.assertIsNone(result["point"])
                self.assertEqual(json.loads(result["raw"])["reason"], reason)

    def test_task_state_resets_and_malformed_inputs_fail(self):
        self.runner.run.return_value = self.prediction(status=(0., 1., 0.))
        self.predict()
        self.predict()
        self.assertEqual(self.runner.run.call_args.args[0].times, [0.] * 60)
        self.runner.run.return_value = self.prediction([[float("nan"), 0, 1, 0, 0]])
        with self.assertRaises(ValueError):
            self.predict()
        with self.assertRaises(ValueError):
            dexter._predict(self.runner, self.image, " ")
        with self.assertRaises(ValueError):
            dexter._predict(self.runner, self.image.convert("L"), "Click the item")
        with self.assertRaises(ValueError):
            dexter._predict(self.runner, self.image.resize((640, 400)), "Click the item")

    def test_incomplete_local_checkpoint_cannot_start_or_download(self):
        from dexter_server.runner import ModelDirError

        with TemporaryDirectory() as folder, patch("dexter_server.runner.snapshot_download") as download:
            with self.assertRaises(ModelDirError):
                dexter.load(Path(folder))
            download.assert_not_called()
        self.assertNotIn("vla_client", sys.modules)
        self.assertNotIn("dexter_server.server", sys.modules)
