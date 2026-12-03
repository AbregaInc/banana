"""Service deploys: every deploy contains what is live, production comes from main, a hotfix is the
one named way around that, and every deploy is recorded (tools/release/deploy_guard.py, deploy_log.py,
and the way tools/release/deploy-service.sh uses them)."""
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / f"tools/release/{name}.py")
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module


guard, log = load("deploy_guard"), load("deploy_log")


class Repo:
    """A tiny history:   A - L(live) - M(main)        L - F(feature)        L - H(hotfix)        A - U(unrelated)"""

    def __init__(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = self.dir.name
        self.git("init", "-q", "-b", "main"); self.git("config", "user.email", "t@example.com"); self.git("config", "user.name", "t")
        self.a = self.commit("a")
        self.live = self.commit("live")
        self.main = self.commit("main work")          # main = A - L - M
        self.git("checkout", "-q", "-b", "feature", self.live); self.feature = self.commit("feature")
        self.git("checkout", "-q", "-b", "hotfix", self.live); self.hotfix = self.commit("hotfix")
        self.git("checkout", "-q", "-b", "unrelated", self.a); self.unrelated = self.commit("unrelated")

    def git(self, *args):
        return subprocess.run(["git", "-C", self.path, *args], capture_output=True, text=True, check=True).stdout.strip()

    def commit(self, message):
        self.git("commit", "-q", "--allow-empty", "-m", message)
        return self.git("rev-parse", "HEAD")

    def contains(self, ancestor, descendant):
        return subprocess.run(["git", "-C", self.path, "merge-base", "--is-ancestor", ancestor, descendant], capture_output=True).returncode == 0

    def exists(self, rev):
        return subprocess.run(["git", "-C", self.path, "cat-file", "-e", f"{rev}^{{commit}}"], capture_output=True).returncode == 0

    def check(self, target, head, live=None, **flags):
        return guard.problems(target, head, self.live if live is None else live, self.main,
                              contains=self.contains, exists=self.exists, **flags)


class GuardTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.repo = Repo()

    def stop(self, *args, **kw):
        return self.repo.check(*args, **kw)[0]

    def test_a_deploy_that_contains_what_is_live_may_go(self):
        self.assertEqual(self.stop("beta", self.repo.feature), [])
        self.assertEqual(self.stop("beta", self.repo.main), [])
        self.assertEqual(self.stop("prod", self.repo.main), [])

    def test_a_deploy_that_would_drop_what_is_live_is_refused_on_both_targets(self):
        for target in ("beta", "prod"):
            stop = self.stop(target, self.repo.unrelated)
            self.assertTrue(stop and "does not contain the live revision" in stop[0], (target, stop))

    def test_the_live_revision_must_be_known_and_in_the_clone(self):
        self.assertIn("unknown", self.stop("beta", self.repo.main, live="")[0])
        self.assertIn("git fetch", self.stop("beta", self.repo.main, live="f" * 40)[0])

    def test_replacing_what_is_live_is_possible_on_purpose_and_says_so(self):
        stop, notes = self.repo.check("beta", self.repo.unrelated, replace_baseline=True)
        self.assertEqual(stop, [])
        self.assertTrue(any("on purpose" in n for n in notes))

    def test_beta_may_come_from_a_branch_but_production_only_from_main(self):
        self.assertEqual(self.stop("beta", self.repo.feature), [])
        stop = self.stop("prod", self.repo.feature)
        self.assertTrue(stop and "not on" in stop[0] and "deployed from main" in stop[0], stop)

    def test_a_hotfix_is_the_named_way_around_and_must_be_merged_after(self):
        stop, notes = self.repo.check("prod", self.repo.hotfix, hotfix=True)
        self.assertEqual(stop, [])
        self.assertTrue(any("HOTFIX" in n and "main" in n for n in notes))

    def test_a_hotfix_still_has_to_contain_what_is_live(self):
        self.assertTrue(self.stop("prod", self.repo.unrelated, hotfix=True))

    def test_a_hotfix_does_not_replace_what_is_live(self):
        self.assertTrue(any("do not go together" in s for s in self.stop("prod", self.repo.hotfix, hotfix=True, replace_baseline=True)))

    def test_production_from_main_while_replacing_what_is_live_is_the_convergence_deploy(self):
        """Production once ran a curated copy: the first deploy from main replaces it, on purpose."""
        stop, notes = self.repo.check("prod", self.repo.main, live=self.repo.unrelated, replace_baseline=True)
        self.assertEqual(stop, [])

    def test_an_unknown_target_is_refused(self):
        self.assertTrue(self.stop("staging", self.repo.main))

    def test_the_command_line_exits_1_and_says_why(self):
        run = subprocess.run(["python3", str(ROOT / "tools/release/deploy_guard.py"), "check", "prod", "--head", "a" * 40,
                              "--live", ""], capture_output=True, text=True, cwd=self.repo.path)
        self.assertEqual(run.returncode, 1)
        self.assertIn("unknown", run.stdout)


class DeployLogTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory(); self.addCleanup(self.dir.cleanup)
        self.old = {k: os.environ.get(k) for k in ("BANANA_DEPLOY_LOG", "BANANA_AGENT")}
        os.environ["BANANA_DEPLOY_LOG"] = str(Path(self.dir.name) / "deploys.jsonl")
        self.addCleanup(lambda: [os.environ.pop(k, None) if v is None else os.environ.update({k: v}) for k, v in self.old.items()])

    def test_every_event_is_recorded_with_who_and_from_which_branch(self):
        os.environ["BANANA_AGENT"] = "search-fa"
        log.record("beta", "7e8d0a23" + "0" * 32, "started", branch="bberenberg/mail-read-5k")
        log.record("beta", "7e8d0a23" + "0" * 32, "ok", branch="bberenberg/mail-read-5k")
        entries = log.recent(5)
        self.assertEqual([e["status"] for e in entries], ["started", "ok"])
        self.assertEqual({e["who"] for e in entries}, {"search-fa"})
        self.assertEqual(entries[0]["branch"], "bberenberg/mail-read-5k")
        self.assertIn("search-fa", log.show(entries))

    def test_recent_returns_only_the_last_few_and_skips_damaged_lines(self):
        for n in range(6):
            log.record("prod", f"{n}" * 40, "ok")
        with open(os.environ["BANANA_DEPLOY_LOG"], "a") as handle:
            handle.write("not json\n")
        self.assertEqual([e["revision"][0] for e in log.recent(3)], ["3", "4", "5"])

    def test_nothing_recorded_says_so(self):
        self.assertIn("no deploys recorded", log.show(log.recent()))

    def test_a_status_must_be_known(self):
        with self.assertRaises(SystemExit):
            log.record("beta", "a" * 40, "maybe")


class DeployScriptTests(unittest.TestCase):
    script = (ROOT / "tools/release/deploy-service.sh").read_text()

    def test_production_without_the_flag_is_refused_before_anything_else(self):
        run = subprocess.run(["tools/release/deploy-service.sh", "prod"], cwd=ROOT, capture_output=True, text=True, timeout=60)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("--yes-prod", run.stdout + run.stderr)

    def test_the_guard_the_approval_and_the_record_all_come_before_any_work(self):
        order = [self.script.index(marker) for marker in (
            "deploy_guard.py check", 'approval.py require deploy prod --bind-revision', 'deploy_log.py record "$target" "$rev" started', "npm ci")]
        self.assertEqual(order, sorted(order), "guard, then approval, then the record, then work")

    def test_a_real_deploy_takes_the_lock_and_a_dry_run_does_not(self):
        self.assertIn('exec tools/agents/xcode-lock.sh -l "deploy-$target"', self.script)
        self.assertIn('[ "$DRY_RUN" != 1 ] && [ -z "${BANANA_DEPLOY_LOCKED:-}" ]', self.script)

    def test_the_approval_is_spent_by_a_good_production_deploy_only(self):
        self.assertIn("approval.py consume deploy prod", self.script)
        self.assertLess(self.script.index("smoke"), self.script.index("approval.py consume deploy prod"))

    def test_the_hotfix_flag_exists_and_is_passed_to_the_guard(self):
        self.assertIn("--hotfix) hotfix=1", self.script)
        self.assertIn("guard_flags+=(--hotfix)", self.script)

    def test_defer_migration_rejects_bad_or_missing_names(self):
        for bad in (["--defer-migration", "../bad.sql"], ["--defer-migration", "9999_missing.sql"], ["--defer-migration"]):
            run = subprocess.run(["tools/release/deploy-service.sh", "beta", "--dry-run", *bad],
                                 cwd=ROOT, capture_output=True, text=True, timeout=60)
            self.assertNotEqual(run.returncode, 0, bad)
            self.assertIn("defer-migration", run.stdout + run.stderr)

    def test_defer_migration_refuses_to_run_wrangler_apply_alongside_deferred_migrations(self):
        self.assertIn("--defer-migration)", self.script)
        self.assertIn("cannot run wrangler d1 migrations apply while deferred migrations remain pending", self.script)


if __name__ == "__main__":
    unittest.main()
