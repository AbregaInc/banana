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
import chats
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
        clock = generate.scene_clock({'route': ['--plan']})
        self.assertEqual(generate.at_home(clock), ['-tripTimeZoneHome', clock['TZ']])
        self.assertEqual(generate.at_home({}), [])
        source = (Path(__file__).resolve().parents[2] / 'Banana/Model/TripTimeZone.swift').read_text()
        self.assertIn('homeKey = "tripTimeZoneHome"', source)

    def test_the_status_bar_shows_the_scenes_day(self):
        evening = datetime.datetime(2027, 1, 2, 3, 0, tzinfo=datetime.timezone.utc)
        shown = datetime.datetime.fromisoformat(generate.status_bar_time({'TZ': 'Asia/Dhaka'}, evening)).astimezone()
        self.assertEqual((shown.day, shown.hour, shown.minute), (2, 9, 41))
        shown = datetime.datetime.fromisoformat(generate.status_bar_time({'TZ': 'America/New_York'}, evening)).astimezone()
        self.assertEqual((shown.day, shown.hour, shown.minute), (1, 9, 41))
        shown = datetime.datetime.fromisoformat(generate.status_bar_time({}, evening)).astimezone()
        self.assertEqual(shown.date(), evening.astimezone().date())
        self.assertEqual(generate.status_bar_time(None), '9:41')
        self.assertRegex(generate.status_bar_time({'TZ': 'Asia/Dhaka'}, evening), r'T09:41:00\.000[+-]')


class StatusBarTests(unittest.TestCase):
    def test_the_date_is_set_last_and_alone_so_the_simulator_keeps_its_year(self):
        calls = []
        with patch.object(generate, 'run', lambda command, **_: calls.append(command)):
            generate.deterministic_status_bar('device', {'TZ': 'Asia/Dhaka'})
        self.assertEqual(calls[-1][-2], '--time')
        self.assertEqual(len([c for c in calls if '--time' in c]), 1)
        self.assertNotIn('--batteryState', calls[-1])
        self.assertIn('--batteryState', calls[0])


class ChatCaptureTests(unittest.TestCase):
    def test_the_last_message_is_just_before_the_status_bar_time_or_now(self):
        for hour in range(24):
            now = datetime.datetime(2027, 1, 15, hour, 30, tzinfo=datetime.timezone.utc)
            zone = ZoneInfo(generate.morning_zone(now))
            shown = datetime.datetime.fromtimestamp(chats.last_message({'TZ': str(zone)}, now), zone)
            self.assertLess(shown, now)
            self.assertEqual(shown.date(), now.astimezone(zone).date())
            self.assertLessEqual((shown.hour, shown.minute), (9, 36))

    def test_a_beta_build_is_shown_under_the_products_name(self):
        shown = chats.presented({'CFBundleDisplayName': 'Banana Local Beta', 'CFBundleVersion': '281'})
        self.assertEqual((shown['CFBundleDisplayName'], shown['CFBundleName']), ('Banana', 'Banana'))
        self.assertEqual((shown['CFBundleIdentifier'], shown['CFBundleVersion']), (chats.BUNDLE, '281'))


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
