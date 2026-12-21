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

    def test_a_pages_ellipsis_menu_is_a_page_menu_and_a_rows_own_menu_says_what_it_acts_on(self):
        page = 'Menu {\n    Button("Archive") {}\n} label: {\n    Image(systemName: "ellipsis")\n}\n.accessibilityLabel("More")\n'
        self.assertEqual(rules.page_menu_findings('Banana/Views/A.swift', page),
                         ["Banana/Views/A.swift:1: a page's … menu is a PageMenu, so it ends with Report a Problem"])
        self.assertEqual(rules.page_menu_findings('Banana/Views/A.swift', 'Page' + page), [])
        circle = 'x\n        Menu { items } label: { Image(systemName: "ellipsis.circle") }\n'
        self.assertEqual(len(rules.page_menu_findings('BananaMac/B.swift', circle)), 1)
        row = 'Menu { actions } label: { Image(systemName: "ellipsis.circle") }\n    .fixedSize()\n    .accessibilityIdentifier("mealInbox.more")\n'
        self.assertEqual(rules.page_menu_findings('Banana/Views/A.swift', row), [])
        other = 'Menu { items } label: { Image(systemName: "line.3.horizontal") }\n.contextMenu { Button("Copy") {} }\n'
        self.assertEqual(rules.page_menu_findings('Banana/Views/A.swift', other), [])
        self.assertEqual(rules.page_menu_findings('tools/x/main.swift', page), [])

    def test_modern_url_path_rule_enforces_migrated_targets_only(self):
        legacy = (
            'let a = dir.appendingPathComponent("file.json")\n'
            'let b = URL(fileURLWithPath: "/tmp/a", isDirectory: true)\n'
            'let c = FileManager.default.fileExists(atPath: a.path)\n'
            'let d = "path: \\(b.path)"\n'
            'var e = a\n'
            'e.appendPathComponent("sub", isDirectory: true)\n'
        )
        self.assertEqual(len(rules.url_path_findings('Shared/A.swift', legacy)), 5)
        self.assertEqual(len(rules.url_path_findings('Banana/Model/A.swift', legacy)), 5)
        self.assertEqual(rules.url_path_findings('BananaTests/A.swift', legacy), [])
        self.assertEqual(rules.url_path_findings('tools/A.swift', legacy), [])

        modern = (
            'let a = dir.appending(path: "file.json")\n'
            'let b = URL(filePath: "/tmp/a", directoryHint: .isDirectory)\n'
            'let c = FileManager.default.fileExists(atPath: a.path(percentEncoded: false))\n'
            'let d = "waveform.path.ecg"\n'
            'var comps = URLComponents(string: "https://example.com")!\n'
            'comps.path = "/v1/test"\n'
            'comps.path += "/items"\n'
            'let p = comps.path\n'
            'reporter.path.start(queue: q)\n'
            'let row: (path: String, mime: String?)? = nil\n'
            'let ok = row.path\n'
        )
        self.assertEqual(rules.url_path_findings('Banana/Model/A.swift', modern), [])

        mixed = (
            'func first() {\n'
            '    var url = URLComponents(string: "https://example.com")!\n'
            '    url.path = "/v1"\n'
            '}\n'
            'func second(_ url: URL) -> Bool {\n'
            '    url.path.hasSuffix("/move")\n'
            '}\n'
        )
        self.assertEqual(len(rules.url_path_findings('Banana/Model/A.swift', mixed)), 1)

    def test_url_path_detection_uses_types_instead_of_receiver_names(self):
        code = (
            'func save(_ record: Receipt, _ item: Attachment?) {\n'
            '    let destination = URL(filePath: record.path)\n'
            '    let other = item?.path\n'
            '    print(destination.path)\n'
            '}\n'
            'func show(_ saved: URL, _ attachment: URL?) {\n'
            '    print(saved.path, attachment?.path)\n'
            '}\n'
        )
        findings = rules.url_path_findings('Banana/Model/A.swift', code)
        self.assertEqual([f.split(':')[1] for f in findings], ['4', '7', '7'])

    def test_observable_object_rule_blocks_new_conformances_and_keeps_allowlist_current(self):
        legacy = 'final class NewStore: ObservableObject {\n    @Published var count = 0\n}\n'
        self.assertEqual(
            rules.observable_object_findings('Banana/Model/NewStore.swift', legacy),
            ['Banana/Model/NewStore.swift:1: new ObservableObject conformance (use @Observable)'],
        )
        self.assertEqual(
            rules.observable_object_findings('Banana/Model/AppSettings.swift', legacy),
            ['Banana/Model/AppSettings.swift:1: new ObservableObject conformance (use @Observable)'],
        )
        self.assertEqual(
            rules.observable_object_findings('Banana/Model/PlayerController.swift', legacy),
            ['Banana/Model/PlayerController.swift:1: new ObservableObject conformance (use @Observable)'],
        )
        self.assertEqual(
            rules.observable_object_findings('Banana/Model/PlaybackClock.swift', legacy),
            ['Banana/Model/PlaybackClock.swift:1: new ObservableObject conformance (use @Observable)'],
        )
        modern = '@Observable\nfinal class NewStore {\n    var count = 0\n}\n'
        self.assertEqual(rules.observable_object_findings('Banana/Model/NewStore.swift', modern), [])
        quoted = 'let note = "final class X: ObservableObject {}"\n'
        self.assertEqual(rules.observable_object_findings('Banana/Model/NewStore.swift', quoted), [])
        self.assertEqual(rules.observable_object_findings('docs/Example.swift', legacy), [])
        for rel in sorted(rules.OBSERVABLE_OBJECT_ALLOWLIST):
            path = ROOT / rel
            self.assertTrue(path.is_file(), f'missing allowlisted file {rel}')
            code = rules.swift_code_only(path.read_text(errors='replace'))
            self.assertIsNotNone(rules.OBSERVABLE_OBJECT_DECL.search(code), f'stale allowlist entry {rel}')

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
