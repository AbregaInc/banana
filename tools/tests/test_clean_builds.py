import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class CleanBuildsTests(unittest.TestCase):
    def test_a_folder_it_cannot_delete_is_reported_and_the_rest_is_still_cleared(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "tools").mkdir()
            (root / "bin").mkdir()
            shutil.copy(ROOT / "tools/clean-builds.sh", root / "tools/clean-builds.sh")
            for name, text in (("pgrep", "exit 1"), ("ps", "exit 0")):
                stub = root / "bin" / name
                stub.write_text("#!/bin/sh\n" + text + "\n")
                stub.chmod(0o755)
            stuck = root / "first/.build/sim"
            locked = stuck / "Banana.app"
            locked.mkdir(parents=True)
            (locked / "Info.plist").write_text("held")
            locked.chmod(0o555)
            later = root / "second/.build/sim"
            later.mkdir(parents=True)
            (later / "product").write_text("build output")
            env = dict(os.environ, BANANA_XCODE_CAS=str(root / "no-cache"), TMPDIR=str(root),
                       PATH=str(root / "bin") + os.pathsep + os.environ["PATH"])
            try:
                result = subprocess.run(["sh", "tools/clean-builds.sh", str(stuck), str(later)], cwd=root, env=env,
                                        capture_output=True, text=True)
            finally:
                locked.chmod(0o755)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn(f"could not delete {stuck}", result.stdout)
            self.assertIn("1 could not be deleted", result.stdout)
            self.assertFalse(later.exists())
            self.assertTrue((locked / "Info.plist").exists())


if __name__ == "__main__":
    unittest.main()
