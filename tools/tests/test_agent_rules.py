"""Rules from AGENTS.md that code can check, so they need no prose.

Run: python3 -m unittest discover -s tools/tests -p test_agent_rules.py
"""
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


def tracked(*patterns):
    out = subprocess.run(['git', 'ls-files', '-z', '--', *patterns], cwd=ROOT, check=True,
                         capture_output=True).stdout.decode()
    return [ROOT / p for p in out.split('\0') if p]


# xcodebuild used as a command that compiles (not -version, -xctestrun runs, test-without-building,
# pgrep, or a wrapper function that adds the lock itself).
COMPILING = re.compile(r"""(?<![\w-])['"]?xcodebuild['"]?(?![\w(-])(?!\s*-version)""")
NOT_COMPILING = ('test-without-building', '-xctestrun', 'pgrep', '-version', '-exportArchive')
INVOKED = ('-project', '-workspace', 'build_args')
LOCKED = ('xcode-lock', 'banana_xcode', '_bx_lock')


class AgentRuleTests(unittest.TestCase):
    def test_compiles_in_tools_take_the_build_lock(self):
        # Two compiles at once each use every core; the build lock queues them (AGENTS.md, The shared Mac).
        offenders = []
        for path in tracked('tools/*.sh', 'tools/*.py', 'tools/**/*.sh', 'tools/**/*.py'):
            if path.name == 'config.sh' or path.parent.name == 'tests':
                continue
            lines = path.read_text(errors='replace').splitlines()
            for i, line in enumerate(lines):
                code = line.split('#', 1)[0] if path.suffix in ('.sh', '.py') else line
                if not COMPILING.search(code):
                    continue
                statement = ' '.join(lines[max(0, i - 3):i + 4])
                if not any(word in statement for word in INVOKED):
                    continue
                if any(word in statement for word in NOT_COMPILING) or any(word in statement for word in LOCKED):
                    continue
                offenders.append(f'{path.relative_to(ROOT)}:{i + 1}: {line.strip()}')
        self.assertEqual(offenders, [], 'run compiles through banana_xcode or tools/agents/xcode-lock.sh')

    def test_app_storage_keys_have_no_dots(self):
        # A dotted @AppStorage key is read as a key path by KVO-backed observation and re-renders
        # the view several times a second.
        offenders = [f'{p.relative_to(ROOT)}:{n}: {line.strip()}'
                     for p in tracked('*.swift')
                     for n, line in enumerate(p.read_text(errors='replace').splitlines(), 1)
                     if re.search(r'@AppStorage\(\s*"[^"]*\.[^"]*"', line)]
        self.assertEqual(offenders, [], 'use dot-free @AppStorage keys')

    def test_agent_doc_links_resolve(self):
        # A moved or renamed doc leaves AGENTS.md pointing nowhere; agents then follow no rule at all.
        missing = []
        for doc in (ROOT / 'AGENTS.md', ROOT / 'docs/agents/OPERATIONS.md'):
            for target in re.findall(r'\]\(([^)#\s]+)', doc.read_text()):
                if '://' not in target and not (doc.parent / target).exists():
                    missing.append(f'{doc.relative_to(ROOT)} -> {target}')
            for target in re.findall(r'`((?:docs|tools)/[^`\s]+)`', doc.read_text()):
                path = target.split(' ')[0].rstrip('/')
                if '<' not in path and '*' not in path and not (ROOT / path).exists():
                    missing.append(f'{doc.relative_to(ROOT)} -> {path}')
        self.assertEqual(missing, [])


if __name__ == '__main__':
    unittest.main()
