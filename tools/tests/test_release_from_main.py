"""release_from_main: a release is built from origin/main itself, detached, never a feature branch.

Run: python3 -m unittest discover -s tools/tests -p test_release_from_main.py
"""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

LIB = Path(__file__).resolve().parents[1] / 'release/lib.sh'
NAMES = ('say', 'die', 'require_clean_tree', 'release_from_main')


def functions():
    text = LIB.read_text()
    out = []
    for name in NAMES:
        match = re.search(rf'^{name}\(\) {{.*?^}}$|^{name}\(\) {{.*?}}$', text, re.S | re.M)
        assert match, name
        out.append(match.group(0))
    return '\n'.join(out)


def git(cwd, *args):
    return subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@plan.example', *args], cwd=cwd,
                          check=True, capture_output=True, text=True).stdout.strip()


class ReleaseFromMainTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); root = Path(self.tmp.name)
        origin = root / 'origin.git'; git(root, 'init', '-q', '--bare', '-b', 'main', str(origin))
        self.repo = root / 'repo'; git(root, 'clone', '-q', str(origin), str(self.repo))
        git(self.repo, 'checkout', '-q', '-b', 'main')
        (self.repo / 'a').write_text('1'); git(self.repo, 'add', '.'); git(self.repo, 'commit', '-q', '-m', 'one')
        git(self.repo, 'push', '-q', 'origin', 'main')
        self.main = git(self.repo, 'rev-parse', 'HEAD')
        # The re-run "script" reports where it runs from.
        self.script = root / 'script.sh'
        self.script.write_text('#!/bin/bash\necho "RERUN $(git rev-parse HEAD) $(git symbolic-ref -q --short HEAD || echo detached)"\n')
        self.script.chmod(0o755)
        self.harness = root / 'harness.sh'
        self.harness.write_text('set -uo pipefail\nDRY_RUN=${DRY_RUN:-0}\n' + functions() +
                                '\nrelease_from_main "$@"\necho CONTINUES\n')

    def tearDown(self):
        self.tmp.cleanup()

    def run_it(self, dry=False):
        env = {'PATH': '/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin', 'HOME': self.tmp.name,
               'DRY_RUN': '1' if dry else '0'}
        return subprocess.run(['bash', str(self.harness), str(self.script)], cwd=self.repo, env=env,
                              capture_output=True, text=True)

    def test_main_at_origin_main_continues_in_place(self):
        out = self.run_it().stdout
        self.assertIn('CONTINUES', out); self.assertNotIn('RERUN', out)

    def test_feature_branch_switches_to_detached_origin_main_and_reruns(self):
        git(self.repo, 'checkout', '-q', '-b', 'feature')
        (self.repo / 'b').write_text('2'); git(self.repo, 'add', '.'); git(self.repo, 'commit', '-q', '-m', 'wip')
        out = self.run_it().stdout
        self.assertIn(f'RERUN {self.main} detached', out)
        self.assertNotIn('CONTINUES', out)

    def test_feature_branch_at_origin_main_is_not_a_release_checkout(self):
        git(self.repo, 'checkout', '-q', '-b', 'ship/beta-1')
        self.assertIn(f'RERUN {self.main} detached', self.run_it().stdout)

    def test_dirty_tree_is_refused(self):
        git(self.repo, 'checkout', '-q', '-b', 'feature')
        (self.repo / 'a').write_text('changed')
        result = self.run_it()
        self.assertNotIn('RERUN', result.stdout); self.assertNotIn('CONTINUES', result.stdout)
        self.assertIn('commit or remove these first', result.stderr)
        self.assertEqual(git(self.repo, 'symbolic-ref', '--short', 'HEAD'), 'feature')

    def test_dry_run_changes_nothing(self):
        git(self.repo, 'checkout', '-q', '-b', 'feature')
        out = self.run_it(dry=True).stdout
        self.assertIn('would switch', out); self.assertIn('CONTINUES', out)
        self.assertEqual(git(self.repo, 'symbolic-ref', '--short', 'HEAD'), 'feature')


if __name__ == '__main__':
    unittest.main()
