"""tools/release/status.py says, in words, how what a service serves sits against main."""
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("status", ROOT / "tools/release/status.py")
status = importlib.util.module_from_spec(spec); spec.loader.exec_module(status)


def words(live, ancestors=(), have=True, behind=0):
    return status.relation(live, "origin/main", exists=lambda rev: have,
                           is_ancestor=lambda a, b: (a, b) in ancestors, count=lambda a, b: behind)


class OpenVersionTests(unittest.TestCase):
    def closed(self, version, *seen, platform="IOS"):
        return status.closed_by([dict(platform=p, versionString=v, appStoreState=s) for p, v, s in seen], platform, version)

    def test_an_approved_version_and_everything_below_it_is_closed(self):
        seen = [("IOS", "1.0.9", "REPLACED_WITH_NEW_VERSION"), ("IOS", "1.1.0", "READY_FOR_SALE")]
        for version in ("1.1.0", "1.1", "1.0.9", "1.0.10"):
            self.assertEqual(self.closed(version, *seen), "1.1.0", version)
        for version in ("1.1.1", "1.2", "1.1.10", "2.0.0"):
            self.assertIsNone(self.closed(version, *seen), version)

    def test_a_version_still_in_review_or_approved_on_the_other_platform_is_open(self):
        self.assertIsNone(self.closed("1.1.0", ("IOS", "1.1.0", "IN_REVIEW"), ("MAC_OS", "1.1.0", "READY_FOR_SALE")))
        self.assertEqual(self.closed("1.1.0", ("IOS", "1.1.0", "PENDING_DEVELOPER_RELEASE")), "1.1.0")


class RelationTests(unittest.TestCase):
    def test_a_service_that_did_not_answer_is_unknown_not_fine(self):
        self.assertIn("UNKNOWN", words(""))

    def test_a_commit_missing_from_the_clone_says_to_fetch(self):
        self.assertIn("git fetch", words("abc", have=False))

    def test_main_itself(self):
        self.assertEqual(words("abc", {("abc", "origin/main")}, behind=0), "on main, up to date")

    def test_an_older_commit_on_main_is_behind_by_how_many(self):
        self.assertEqual(words("abc", {("abc", "origin/main")}, behind=12), "on main, 12 commit(s) behind")

    def test_a_commit_that_is_not_on_main_is_called_out(self):
        text = words("abc", set(), behind=263)
        self.assertIn("NOT on main", text)
        self.assertIn("263", text)


class NextBuildTests(unittest.TestCase):
    def test_one_past_the_highest_seen_in_tags_or_at_apple(self):
        self.assertEqual(status.next_build_number(["mac-beta-v1.0.8-204", "mac-v1.0.5-187"], [191, 190])[0], 205)
        self.assertEqual(status.next_build_number(["mac-v1.0.5-187"], [191, 190])[0], 192)

    def test_it_says_where_the_highest_came_from(self):
        self.assertEqual(status.next_build_number(["appstore-v1.0.8-206", "mac-beta-v1.0.8-204"], [191]), (207, "an App Store tag"))
        self.assertEqual(status.next_build_number(["mac-beta-v1.0.8-204"], [191])[1], "a Mac tag")
        self.assertEqual(status.next_build_number(["mac-v1.0.5-187"], [191])[1], "App Store Connect")

    def test_with_nothing_seen_it_starts_at_one(self):
        self.assertEqual(status.next_build_number([], [])[0], 1)

    def test_a_tag_without_a_number_is_ignored(self):
        self.assertEqual(status.next_build_number(["mac-beta-vNEXT"], [10])[0], 11)


class SiteDeployStatusTests(unittest.TestCase):
    def test_latest_site_deploy_picks_most_recent_ok_site_entry(self):
        entries = [
            {"at": "2026-12-01T10:00:00", "target": "site", "revision": "11111111", "status": "ok"},
            {"at": "2026-12-02T10:00:00", "target": "prod", "revision": "22222222", "status": "ok"},
            {"at": "2026-12-03T10:00:00", "target": "site", "revision": "33333333", "status": "failed"},
        ]
        self.assertEqual(status.latest_site_deploy(entries)["revision"], "11111111")

    def test_latest_site_deploy_returns_none_without_ok_site_entry(self):
        entries = [{"at": "2026-12-02T10:00:00", "target": "beta", "revision": "22222222", "status": "ok"}]
        self.assertIsNone(status.latest_site_deploy(entries))


class PublishGuardTests(unittest.TestCase):
    def _make_repo(self) -> tuple[tempfile.TemporaryDirectory, Path, Path]:
        tmp = tempfile.TemporaryDirectory()
        root = Path(tmp.name)
        bare = root / "origin.git"
        work = root / "work"
        subprocess.run(["git", "init", "-q", "--bare", str(bare)], check=True)
        subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True)
        subprocess.run(["git", "-C", str(work), "config", "user.email", "t@example.com"], check=True)
        subprocess.run(["git", "-C", str(work), "config", "user.name", "t"], check=True)
        (work / "LandingPage").mkdir()
        shutil.copy2(ROOT / "LandingPage/publish.sh", work / "LandingPage/publish.sh")
        subprocess.run(["git", "-C", str(work), "add", "LandingPage/publish.sh"], check=True)
        subprocess.run(["git", "-C", str(work), "commit", "-q", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(work), "remote", "add", "origin", str(bare)], check=True)
        subprocess.run(["git", "-C", str(work), "push", "-q", "-u", "origin", "main"], check=True)
        return tmp, work, bare

    def test_publish_dry_run_refuses_dirty_tree(self):
        tmp, work, _ = self._make_repo()
        with tmp:
            (work / "stray.txt").write_text("dirty\n")
            res = subprocess.run([str(work / "LandingPage/publish.sh"), "--dry-run"], capture_output=True, text=True)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("not clean", res.stderr)

    def test_publish_dry_run_refuses_non_main_branch(self):
        tmp, work, _ = self._make_repo()
        with tmp:
            subprocess.run(["git", "-C", str(work), "checkout", "-q", "-b", "feature"], check=True)
            res = subprocess.run([str(work / "LandingPage/publish.sh"), "--dry-run"], capture_output=True, text=True)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("not from branch feature", res.stderr)

    def test_publish_dry_run_refuses_unpushed_main(self):
        tmp, work, _ = self._make_repo()
        with tmp:
            (work / "extra.txt").write_text("ahead\n")
            subprocess.run(["git", "-C", str(work), "add", "extra.txt"], check=True)
            subprocess.run(["git", "-C", str(work), "commit", "-q", "-m", "ahead"], check=True)
            res = subprocess.run([str(work / "LandingPage/publish.sh"), "--dry-run"], capture_output=True, text=True)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("does not match origin/main", res.stderr)

    def test_publish_records_started_and_ok_after_wrangler_subdir_cd(self):
        self._publish_and_check_log(detached=False)

    def test_publish_from_detached_origin_main_deploys(self):
        self._publish_and_check_log(detached=True)

    def _publish_and_check_log(self, detached: bool):
        tmp, work, _ = self._make_repo()
        with tmp:
            tools_dir = work / "tools/release"
            tools_dir.mkdir(parents=True)
            shutil.copy2(ROOT / "tools/release/deploy_log.py", tools_dir / "deploy_log.py")
            (work / "LandingPage/site").mkdir()
            for script in ("build_content.py", "check_site.py", "mac_release.py"):
                (work / "LandingPage" / script).write_text("import sys; sys.exit(0)\n")
            bin_dir = Path(tmp.name) / "bin"
            bin_dir.mkdir()
            for tool in ("uv", "volta"):
                p = bin_dir / tool
                p.write_text("#!/bin/sh\nexit 0\n")
                p.chmod(0o755)
            subprocess.run(["git", "-C", str(work), "add", "-A"], check=True)
            subprocess.run(["git", "-C", str(work), "commit", "-q", "-m", "fixtures"], check=True)
            subprocess.run(["git", "-C", str(work), "push", "-q", "origin", "main"], check=True)
            sha = subprocess.run(["git", "-C", str(work), "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
            if detached:
                subprocess.run(["git", "-C", str(work), "checkout", "-q", "--detach"], check=True)
            log_file = Path(tmp.name) / "deploys.jsonl"
            env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "BANANA_DEPLOY_LOG": str(log_file)}
            res = subprocess.run([str(work / "LandingPage/publish.sh")], capture_output=True, text=True, env=env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            rows = [(json.loads(line)["target"], json.loads(line)["revision"], json.loads(line)["status"]) for line in log_file.read_text().splitlines()]
            self.assertEqual(rows, [("site", sha, "started"), ("site", sha, "ok")])


if __name__ == "__main__":
    unittest.main()
