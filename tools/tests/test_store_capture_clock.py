import contextlib
import datetime
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from zoneinfo import ZoneInfo

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'app-store'))
import generate


class CaptureClockTests(unittest.TestCase):
    def test_a_capture_at_any_hour_shows_mid_morning(self):
        for month in (1, 7):
            for hour in range(24):
                now = datetime.datetime(2027, month, 15, hour, 30, tzinfo=datetime.timezone.utc)
                local = now.astimezone(ZoneInfo(generate.morning_zone(now)))
                self.assertTrue(8 <= local.hour + local.minute / 60 <= 12, (now, local))

    def test_a_reply_that_names_the_time_zone_keeps_the_real_one(self):
        self.assertEqual(generate.scene_clock({'route': ['--assistant-canned']}), {})
        self.assertIn('TZ', generate.scene_clock({'route': ['--plan']}))


class SettledScreenshotTests(unittest.TestCase):
    def shoot(self, frames):
        shown = iter(frames)
        taken = []

        def screenshot(command, **_):
            frame = next(shown)
            taken.append(frame)
            image = Image.new('RGB', (40, 40), 'white')
            if frame is not None:
                image.paste('black', (frame, 0, frame + 20, 40))
            image.save(command[-1])
            return ''

        with tempfile.TemporaryDirectory() as folder, patch.object(generate, 'run', screenshot), \
                patch.object(generate.time, 'sleep'), contextlib.redirect_stdout(io.StringIO()):
            generate.settled_screenshot('device', Path(folder) / 'shot.png', 1)
        return taken

    def test_a_pane_still_sliding_in_is_not_the_capture(self):
        self.assertEqual(self.shoot([None, 0, 5, 10, 10, 15]), [None, 0, 5, 10, 10])

    def test_a_screen_that_never_settles_fails(self):
        with self.assertRaises(RuntimeError):
            self.shoot([None] * 12)
        with self.assertRaises(RuntimeError):
            self.shoot([step % 2 for step in range(12)])


if __name__ == '__main__':
    unittest.main()
