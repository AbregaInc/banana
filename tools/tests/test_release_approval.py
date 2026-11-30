"""Nothing goes to Apple until the owner says so (tools/release/approval.py): an approval is for
one action, one build and one commit, it expires, it is spent by the thing it approved, and every
script that writes to App Store Connect refuses to start without one."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("approval", ROOT / "tools/release/approval.py")
approval = importlib.util.module_from_spec(spec); spec.loader.exec_module(approval)
WORDS = "yes upload 1.0.2 build 192 to the App Store"


class ApprovalTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        self.old = os.environ.get("BANANA_APPROVAL_DIR")
        os.environ["BANANA_APPROVAL_DIR"] = self.home.name
        self.addCleanup(lambda: os.environ.pop("BANANA_APPROVAL_DIR") if self.old is None else os.environ.update(BANANA_APPROVAL_DIR=self.old))

    def test_nothing_is_approved_by_default(self):
        for action, scope in (("upload", "ios:192"), ("upload", "mac:192"), ("submit", "192"), ("listing", "text"), ("beta", "192")):
            self.assertIn("has not approved", approval.problem(action, scope))

    def test_an_approval_needs_the_owners_own_words(self):
        for empty in ("", "yes", "   "):
            with self.assertRaises(SystemExit):
                approval.approve("upload", "ios:192", empty)
        self.assertIsNotNone(approval.problem("upload", "ios:192"))

    def test_an_approval_is_for_one_action_and_one_build(self):
        approval.approve("upload", "ios:192", WORDS)
        self.assertIsNone(approval.problem("upload", "ios:192"))
        self.assertIsNotNone(approval.problem("upload", "mac:192"), "the Mac needs its own word")
        self.assertIsNotNone(approval.problem("upload", "ios:193"), "the next build needs its own word")
        self.assertIsNotNone(approval.problem("submit", "192"), "an upload is not a submission")

    def test_an_approval_expires(self):
        approval.approve("submit", "192", WORDS, now=time.time() - 5 * 3600)
        self.assertIn("expired", approval.problem("submit", "192"))

    def test_an_upload_is_for_the_commit_the_owner_was_told_about(self):
        approval.approve("upload", "ios:192", WORDS)
        path = approval.path_for("upload", "ios:192")
        record = json.loads(path.read_text()); record["revision"] = "0" * 40; path.write_text(json.dumps(record))
        self.assertIn("checked out", approval.problem("upload", "ios:192", bind_revision=True))
        self.assertIsNone(approval.problem("upload", "ios:192"), "only an upload binds the commit")

    def test_the_action_that_uses_it_spends_it(self):
        approval.approve("upload", "mac:192", WORDS)
        approval.consume("upload", "mac:192")
        self.assertIn("has not approved", approval.problem("upload", "mac:192"))
        self.assertEqual(len(list((Path(self.home.name) / "used").glob("*.json"))), 1, "kept as a record")

    def test_it_can_be_withdrawn(self):
        approval.approve("beta", "192", WORDS)
        subprocess.run([sys.executable, str(ROOT / "tools/release/approval.py"), "revoke", "beta", "192"], check=True,
                       env={**os.environ}, capture_output=True)
        self.assertIsNotNone(approval.problem("beta", "192"))

    def test_a_production_service_deploy_needs_its_own_word_for_the_commit(self):
        approval.approve("deploy", "prod", "yes deploy production from main")
        self.assertIsNone(approval.problem("deploy", "prod", bind_revision=True))
        self.assertIsNotNone(approval.problem("deploy", "beta"), "only production asks")
        self.assertIsNotNone(approval.problem("upload", "prod"), "a deploy is not an upload")

    def test_the_record_keeps_the_owners_words(self):
        approval.approve("upload", "ios:192", WORDS)
        self.assertEqual(json.loads(approval.path_for("upload", "ios:192").read_text())["quote"], WORDS)

    def test_odd_actions_and_scopes_are_refused(self):
        for action, scope in (("ship", "x"), ("upload", "../x"), ("upload", ""), ("upload", "a b")):
            with self.assertRaises(SystemExit):
                approval.path_for(action, scope)

    def test_require_explains_how_the_owner_approves(self):
        result = subprocess.run([sys.executable, str(ROOT / "tools/release/approval.py"), "require", "upload", "ios:192"],
                                capture_output=True, text=True, env={**os.environ})
        self.assertEqual(result.returncode, 3)
        self.assertIn("NOT SENT", result.stderr)
        self.assertIn("approve upload ios:192", result.stderr)


class EveryAppleBoundScriptRefusesTests(unittest.TestCase):
    """Each script, run as it would be to send something, stops before it reads a key or opens a
    connection, and says so. (Dry runs are not gated: they only read.)"""

    def run_script(self, *command):
        with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory() as work:
            env = {**os.environ, "BANANA_APPROVAL_DIR": home, "HOME": work}
            for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"):
                env.pop(name, None)   # a refused script must not need them
            return subprocess.run(list(command), cwd=ROOT, capture_output=True, text=True, env=env, timeout=60)

    def assert_refused(self, result):
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertIn("NOT SENT", result.stderr)

    def test_an_ios_upload(self):
        self.assert_refused(self.run_script("tools/testflight.sh", "ios", "9999", "upload", "appstore"))

    def test_a_mac_upload(self):
        self.assert_refused(self.run_script("tools/testflight.sh", "mac", "9999", "upload", "appstore"))

    def test_a_testflight_upload(self):
        self.assert_refused(self.run_script("tools/testflight.sh", "ios", "9999", "upload"))

    def test_a_submission_for_review(self):
        self.assert_refused(self.run_script(sys.executable, "tools/asc-submit.py", "9999", "--apply"))
        self.assert_refused(self.run_script(sys.executable, "tools/asc-submit.py", "9999", "--attach", "--apply"))

    def test_the_public_testflight_group(self):
        self.assert_refused(self.run_script(sys.executable, "tools/asc-public-beta.py", "9999", "--apply"))

    def test_the_listing_text(self):
        with tempfile.TemporaryDirectory() as out:
            self.assert_refused(self.run_script(sys.executable, "tools/app-store/update-draft.py", "--out", out + "/run", "--apply"))

    def test_the_screenshots(self):
        with tempfile.TemporaryDirectory() as out:
            self.assert_refused(self.run_script(sys.executable, "tools/app-store/upload-assets.py", "--out", out + "/run", "--apply"))

    def test_preparing_a_build_is_not_gated(self):
        """prepare and check only archive and export on this Mac."""
        script = (ROOT / "tools/testflight.sh").read_text()
        gate = script.index("approval.py\" require upload")
        self.assertIn('[[ "$mode" == upload ]]', script[gate - 80:gate])
        self.assertNotIn("require upload", script[:script.index("[[ $# -le 4 ]]")])


if __name__ == "__main__":
    unittest.main()
