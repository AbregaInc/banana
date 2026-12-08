from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
import source_rules as rules


def git(cwd, *args):
    return subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@plan.example', *args], cwd=cwd,
                          capture_output=True, text=True)


class SourceRulesTests(unittest.TestCase):
    def test_tracked_source_follows_the_rules(self):
        self.assertEqual(rules.everything(), [])

    def test_scanners_find_comments_and_skip_strings(self):
        swift = 'let a = "// no" + #"/* no "# + """\n  // no\n  """\nlet b = "\\(f("//"))" // yes\n/* yes */'
        self.assertEqual([c for _, c in rules.swift_comments(swift)], ['// yes', '/* yes */'])
        js = "const r = /\\/\\//g; const t = `// no ${x /* yes */} //no`; const s = '// no'; a / b; // yes"
        self.assertEqual([c for _, c in rules.js_comments(js)], ['/* yes */', '// yes'])
        self.assertEqual([c for _, c in rules.python_comments('x = "# no"  # yes\n')], ['# yes'])
        self.assertEqual([c for _, c in rules.shell_comments('a=1\n# yes\ncat <<EOF\n# no\nEOF\n')], ['# yes'])
        self.assertEqual([c for _, c in rules.yaml_comments('a: 1\n# yes\nb: |\n  # no\nrun: |\n  # yes\n')],
                         ['# yes', '# yes'])

    def test_inline_script_metadata_is_not_a_comment(self):
        script = ('#!/usr/bin/env -S uv run --script\n# /// script\n# requires-python = ">=3.11"\n'
                  '# dependencies = ["markdown-it-py==4.0.0"]\n# ///\nimport sys  # yes\n# yes\n')
        self.assertEqual([c for _, c in rules.python_comments(script)], ['#!/usr/bin/env -S uv run --script', '# yes', '# yes'])
        self.assertEqual(rules.comment_findings('tool.py', script),
                         ['tool.py:6: comment \'# yes\'', 'tool.py:7: comment \'# yes\''])
        unclosed = '# /// script\n# dependencies = []\n'
        self.assertEqual(len(rules.python_comments(unclosed)), 2)

    def test_directives_licences_and_out_of_scope_files_are_allowed(self):
        self.assertEqual(rules.comment_findings('Package.swift', '// swift-tools-version: 6.0\n'), [])
        self.assertEqual(rules.comment_findings('a.js', '/*! MIT licence */\n'), [])
        self.assertEqual(rules.comment_findings('docs/x.swift', '// prose\n'), [])
        self.assertEqual(rules.comment_findings('Config/Generated/M.xcconfig', '// generated\n'), [])

    def test_compiles_take_the_lock_and_app_storage_keys_have_no_dots(self):
        bare = "subprocess.run(['xcodebuild', '-project', 'Banana.xcodeproj', 'build'])\n"
        locked = "subprocess.run(['tools/agents/xcode-lock.sh', '-l', 'build', 'xcodebuild', '-project', 'B'])\n"
        self.assertEqual(len(rules.lock_findings('tools/x.py', bare)), 1)
        self.assertEqual(rules.lock_findings('tools/x.py', locked), [])
        self.assertEqual(len(rules.app_storage_findings('A.swift', '@AppStorage("a.b") var x = 1\n')), 1)
        self.assertEqual(rules.app_storage_findings('A.swift', '@AppStorage("ab") var x = 1\n'), [])

    def test_agent_doc_links_must_resolve(self):
        exists = {'docs/agents/OPERATIONS.md', 'tools/config.sh'}.__contains__
        good = 'See [ops](docs/agents/OPERATIONS.md) and `tools/config.sh`.'
        self.assertEqual(rules.doc_link_findings('AGENTS.md', good, exists), [])
        self.assertEqual(len(rules.doc_link_findings('AGENTS.md', 'See [x](docs/gone.md).', exists)), 1)

    def test_pre_commit_hook_checks_only_what_is_staged(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            git(repo, 'init', '-q')
            (repo / 'tools/git-hooks').mkdir(parents=True)
            shutil.copy(ROOT / 'tools/source_rules.py', repo / 'tools/source_rules.py')
            shutil.copy(ROOT / 'tools/git-hooks/pre-commit', repo / 'tools/git-hooks/pre-commit')
            git(repo, 'config', 'core.hooksPath', 'tools/git-hooks')
            (repo / 'A.swift').write_text('let a = 1 // why\n')
            git(repo, 'add', 'A.swift')
            refused = git(repo, 'commit', '-q', '-m', 'comment')
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn('A.swift:1', refused.stderr)
            (repo / 'A.swift').write_text('let a = 1\n')
            git(repo, 'add', 'A.swift')
            (repo / 'A.swift').write_text('let a = 1 // unstaged\n')
            self.assertEqual(git(repo, 'commit', '-q', '-m', 'clean').returncode, 0)


if __name__ == '__main__':
    unittest.main()
