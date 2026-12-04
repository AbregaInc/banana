import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

PUBLISH = Path(__file__).resolve().parents[2] / 'LandingPage/publish.sh'


def git(cwd, *args):
    return subprocess.run(['git', *args], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


class PublishGuardTests(unittest.TestCase):
    """publish.sh deploys exactly origin/main, from main or a detached checkout, never a feature branch."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); root = Path(self.tmp.name)
        origin = root / 'origin.git'; git(root, 'init', '-q', '--bare', '-b', 'main', str(origin))
        self.repo = root / 'repo'; git(root, 'clone', '-q', str(origin), str(self.repo))
        (self.repo / 'LandingPage').mkdir()
        shutil.copy(PUBLISH, self.repo / 'LandingPage/publish.sh')
        git(self.repo, '-c', 'user.name=t', '-c', 'user.email=t@plan.example', 'checkout', '-q', '-b', 'main')
        git(self.repo, 'add', '.')
        git(self.repo, '-c', 'user.name=t', '-c', 'user.email=t@plan.example', 'commit', '-q', '-m', 'site')
        git(self.repo, 'push', '-q', 'origin', 'main')
        # `uv` is the first step after the guard: a stub marks that the guard let the deploy through.
        self.bin = root / 'bin'; self.bin.mkdir()
        (self.bin / 'uv').write_text('#!/bin/sh\necho GUARD_PASSED\nexit 3\n'); (self.bin / 'uv').chmod(0o755)

    def tearDown(self):
        self.tmp.cleanup()

    def publish(self):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}")
        return subprocess.run(['bash', 'LandingPage/publish.sh', '--dry-run'], cwd=self.repo, env=env,
                              capture_output=True, text=True)

    def test_main_at_origin_main_passes(self):
        self.assertIn('GUARD_PASSED', self.publish().stdout)

    def test_feature_branch_at_origin_main_is_refused(self):
        git(self.repo, 'checkout', '-q', '-b', 'ship/beta-1')
        result = self.publish()
        self.assertNotIn('GUARD_PASSED', result.stdout)
        self.assertIn('not from branch ship/beta-1', result.stderr)

    def test_detached_head_at_origin_main_passes(self):
        git(self.repo, 'checkout', '-q', '--detach')
        self.assertIn('GUARD_PASSED', self.publish().stdout)

    def test_head_ahead_of_origin_main_is_refused(self):
        (self.repo / 'feed.xml').write_text('x')
        git(self.repo, 'add', '.')
        git(self.repo, '-c', 'user.name=t', '-c', 'user.email=t@plan.example', 'commit', '-q', '-m', 'feed')
        result = self.publish()
        self.assertNotIn('GUARD_PASSED', result.stdout)
        self.assertIn('does not match origin/main', result.stderr)

    def test_dirty_tree_is_refused(self):
        (self.repo / 'LandingPage/new.txt').write_text('x')
        result = self.publish()
        self.assertNotIn('GUARD_PASSED', result.stdout)
        self.assertIn('working tree is not clean', result.stderr)


if __name__ == '__main__':
    unittest.main()
