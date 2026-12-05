import importlib.util
import os
from pathlib import Path
import tempfile
import time
import unittest

spec = importlib.util.spec_from_file_location('profile_device', Path(__file__).with_name('profile-device.py'))
profiler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(profiler)


class ProcessAttachmentTests(unittest.TestCase):
    def test_name_must_identify_exactly_the_requested_device_process(self):
        app = {'executable': 'file:///Test%20App.app/Test%20App', 'processIdentifier': 31}
        other = {'executable': '/usr/bin/other', 'processIdentifier': 32}
        self.assertTrue(profiler.resolves_to_pid([other, app], 'Test App', 31))
        self.assertFalse(profiler.resolves_to_pid([app, other], 'Test App', 32))
        self.assertFalse(profiler.resolves_to_pid([app, dict(app, processIdentifier=41)], 'Test App', 31))


class RecordingTempCleanupTests(unittest.TestCase):
    def make(self, folder, name, size, age_seconds):
        path = folder / name
        path.write_bytes(b'x' * size)
        stamp = time.time() - age_seconds
        os.utime(path, (stamp, stamp))
        return path

    def test_removes_only_this_recordings_ktrace_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            old = self.make(folder, 'instrumentsOLD.ktrace', 10, age_seconds=600)
            new = self.make(folder, 'instrumentsNEW.ktrace', 20, age_seconds=5)
            other = self.make(folder, 'notes.txt', 5, age_seconds=5)
            result = profiler.remove_recording_temps(folder, time.time() - 60, busy=lambda: False)
            self.assertEqual(result, {'removed': [{'name': 'instrumentsNEW.ktrace', 'bytes': 20}], 'bytes': 20})
            self.assertFalse(new.exists())
            self.assertTrue(old.exists())
            self.assertTrue(other.exists())

    def test_leaves_everything_while_another_recorder_runs(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            new = self.make(folder, 'instrumentsNEW.ktrace', 20, age_seconds=5)
            result = profiler.remove_recording_temps(folder, time.time() - 60, busy=lambda: True)
            self.assertEqual(result, {'skipped': 'another xctrace is running'})
            self.assertTrue(new.exists())

    def test_reports_nothing_when_the_recorder_left_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = profiler.remove_recording_temps(Path(tmp), time.time() - 60, busy=lambda: False)
            self.assertEqual(result, {'removed': [], 'bytes': 0})

    def test_preserves_a_preexisting_recording_touched_during_the_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            existing = self.make(folder, 'instrumentsPEER.ktrace', 10, age_seconds=0)
            self.make(folder, 'instrumentsOWN.ktrace', 20, age_seconds=0)
            result = profiler.remove_recording_temps(folder, time.time() - 1, busy=lambda: False, existing={existing})
            self.assertTrue(existing.exists())
            self.assertEqual(result['removed'], [{'name': 'instrumentsOWN.ktrace', 'bytes': 20}])


if __name__ == '__main__':
    unittest.main()
