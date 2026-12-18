from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "agents"))
import storage


class StorageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        subprocess.run(["git", "init", "-q", self.root], check=True)

    def old(self, name):
        item = self.root / name
        item.mkdir(parents=True, exist_ok=True)
        os.utime(item, (1, 1))
        return item

    def test_retention(self):
        build = self.old(".build/sim/Build")
        scratch = self.old(".build/test-scratch")
        release = self.old(".build/ios-prod/Build")
        study = self.old("private/research/example")
        data = self.old("private/research/example/datasets")
        experiment = self.old("private/research/example/scratch")
        self.assertNotIn(experiment, dict(storage.candidates(self.root, 120)))
        marker = study / ".finalized"
        marker.touch()
        self.assertNotIn(experiment, dict(storage.candidates(self.root, 120)))
        os.utime(marker, (1, 1))
        self.assertEqual(dict(storage.candidates(self.root, 99))[build], 6)
        targets = dict(storage.candidates(self.root, 120))
        self.assertEqual((targets[build], targets[scratch], targets[experiment]), (24, 48, 168))
        for path, hours in targets.items():
            storage.remove(path, hours, False, set(), self.root)
        self.assertTrue(data.exists() and release.exists())
        self.assertFalse(any(path.exists() for path in (build, scratch, experiment)))

    def test_safeguards(self):
        build = self.old(".build/sim/Build")
        storage.remove(build, 24, True, set(), self.root)
        storage.remove(build, 24, False, {build / "app"}, self.root)
        self.assertTrue(build.exists())
        for name in [".keep-build", "debug.dSYM", "test.xcresult", "app.xcarchive"]:
            item = build / name
            item.touch()
            self.assertFalse(storage.eligible(build, float("inf")))
            item.unlink()
        tracked = build / "tracked"
        tracked.touch()
        self.assertFalse(storage.eligible(build, 2))
        subprocess.run(["git", "-C", self.root, "add", tracked], check=True)
        storage.remove(build, 0, False, set(), self.root)
        link = self.root / "link"
        link.symlink_to(build, target_is_directory=True)
        storage.remove(link, 0, False, set())
        self.assertTrue(tracked.exists())

    def test_backup_channels(self):
        for channel in ["Banana", "Banana Beta"]:
            for index in range(1, 4):
                self.old(f"{channel}-{index}-2026010{index}-000000.app")
        self.old("Other.app")
        self.assertEqual({p.name for p in storage.backups(self.root)},
                         {"Banana-1-20260101-000000.app", "Banana Beta-1-20260101-000000.app"})

    def test_build_lock_checks_space_and_releases_on_refusal(self):
        command = self.root / "df"
        command.write_text("echo disk 100 99 1")
        command.chmod(0o755)
        env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                   BANANA_LOCK_DIR=str(self.root / "locks"), BANANA_LOCKS_HELD="")
        wrapper = self.root / "xcode-lock.sh"
        wrapper.write_bytes(Path(storage.__file__).with_name(wrapper.name).read_bytes())
        wrapper.chmod(0o755)
        (self.root / "storage.py").write_text("raise SystemExit(1)")
        result = subprocess.run([wrapper, "true"], env=env, cwd=self.root, capture_output=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse((self.root / "locks/xcode.lock").exists())

    def test_the_compiler_cache_goes_only_over_its_budget_or_when_builds_would_stop(self):
        for size, free, cleared in [(0.6, 36, False), (14.9, 21, False), (15, 120, True), (2, 19.9, True)]:
            with self.subTest(size=size, free=free):
                self.assertEqual(storage.clears_cache(size, free), cleared)

    def test_pressure(self):
        self.assertEqual([storage.tier(n) for n in (19, 20, 50, 100, 150)],
                         ["critical", "urgent", "low", "routine", "healthy"])
        with patch.object(sys, "argv", ["storage.py", "--preflight"]), patch.object(storage, "sweep") as sweep, \
                patch.object(storage, "free_gib", return_value=19), patch.object(Path, "home", return_value=self.root), \
                patch.object(subprocess, "run"):
            with self.assertRaises(SystemExit):
                storage.main()
            sweep.assert_called_once()


if __name__ == "__main__":
    unittest.main()
