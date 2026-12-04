import io
from pathlib import Path
import re
import subprocess
import tokenize
import unittest

ROOT = Path(__file__).resolve().parents[2]
KEEP = re.compile(r'swift-tools-version|swiftlint:|swift-format-ignore|Copyright|SPDX|@license|^/\*!|eslint|@ts-|'
                  r'prettier-ignore|biome-ignore|istanbul|c8 ignore|@vite-ignore|webpack|[@#]__PURE__|<reference|'
                  r'sourceMappingURL|@jsx|^/\*\s*global\s|^#!|coding[:=]|type:|noqa|pragma|pylint|fmt:|isort|'
                  r'pyright|mypy|shellcheck|yamllint')
EXCLUDED = (':!docs', ':!Mockups', ':!Service/public/app/assets/vendor', ':!Banana/Pi/Resources', ':!*.gen.js',
            ':!Config/Generated')


def tracked(*patterns):
    out = subprocess.run(['git', 'ls-files', '-z', '--', *patterns, *EXCLUDED], cwd=ROOT, check=True,
                         capture_output=True).stdout.decode()
    return [ROOT / p for p in out.split('\0') if p]


def comment_end(text, i):
    if text.startswith('//', i):
        j = text.find('\n', i)
        return len(text) if j < 0 else j
    depth, j = 0, i
    while j < len(text):
        if text.startswith('/*', j):
            depth += 1; j += 2
        elif text.startswith('*/', j):
            depth -= 1; j += 2
            if depth == 0:
                return j
        else:
            j += 1
    return len(text)


def swift_comments(text):
    found, i, stack = [], 0, [('code', 0)]
    while i < len(text):
        mode, info = stack[-1]
        if mode == 'code':
            if text.startswith('//', i) or text.startswith('/*', i):
                end = comment_end(text, i)
                found.append((text.count('\n', 0, i) + 1, text[i:end].strip()))
                i = end
                continue
            m = re.match(r'(#*)("""|")', text[i:i + 12])
            if m and (m.group(1) or text[i] == '"'):
                hashes, quote = len(m.group(1)), m.group(2)
                stack.append(('string', (quote, hashes)))
                i += m.end()
                continue
            if text[i] == '(' and info:
                stack[-1] = ('code', info + 1)
            elif text[i] == ')' and info:
                if info == 1:
                    stack.pop()
                else:
                    stack[-1] = ('code', info - 1)
            i += 1
        else:
            quote, hashes = info
            close = quote + '#' * hashes
            escape = '\\' + '#' * hashes
            if text.startswith(close, i):
                stack.pop(); i += len(close)
            elif text.startswith(escape + '(', i):
                stack.append(('code', 1)); i += len(escape) + 1
            elif text.startswith(escape, i):
                i += len(escape) + 1
            else:
                i += 1
    return found


def js_comments(text):
    found, i, stack, last = [], 0, [('code', 0)], ''
    while i < len(text):
        mode, depth = stack[-1]
        c = text[i]
        if mode == 'code':
            if text.startswith('//', i) or text.startswith('/*', i):
                end = comment_end(text, i)
                found.append((text.count('\n', 0, i) + 1, text[i:end].strip()))
                i = end
                continue
            if c in '\'"':
                j = i + 1
                while j < len(text) and text[j] != c and text[j] != '\n':
                    j += 2 if text[j] == '\\' else 1
                i, last = j + 1, 'x'
                continue
            if c == '`':
                stack.append(('template', 0)); i += 1
                continue
            if c == '/' and (last == '' or last in '(,=:[!&|?{};+-*%<>~^' or re.search(r'\b(return|typeof|case|in|of|delete|void|throw|new|else|do)$', text[max(0, i - 8):i].rstrip())):
                j, in_class = i + 1, False
                while j < len(text) and text[j] != '\n':
                    if text[j] == '\\':
                        j += 2; continue
                    if text[j] == '[':
                        in_class = True
                    elif text[j] == ']':
                        in_class = False
                    elif text[j] == '/' and not in_class:
                        break
                    j += 1
                i, last = j + 1, 'x'
                continue
            if c == '{' and depth:
                stack[-1] = ('code', depth + 1)
            elif c == '}' and depth:
                if depth == 1:
                    stack.pop(); i += 1; last = 'x'
                    continue
                stack[-1] = ('code', depth - 1)
            if not c.isspace():
                last = c if not (c.isalnum() or c in '_$') else 'x'
            i += 1
        else:
            if c == '\\':
                i += 2
            elif c == '`':
                stack.pop(); i += 1; last = 'x'
            elif text.startswith('${', i):
                stack.append(('code', 1)); i += 2; last = ''
            else:
                i += 1
    return found


def python_comments(text):
    return [(t.start[0], t.string) for t in tokenize.generate_tokens(io.StringIO(text).readline)
            if t.type == tokenize.COMMENT]


def shell_comments(text):
    if re.search(r'(sed|head|awk|grep)[^\n]*"\$0"', text):
        lines = text.splitlines()
        i = 0
        while i < len(lines) and (lines[i].strip().startswith('#') or not lines[i].strip()):
            i += 1
        text = '\n' * i + '\n'.join(lines[i:])
    found, heredoc, prev = [], None, ''
    for n, line in enumerate(text.splitlines(), 1):
        if heredoc:
            if line.strip() == heredoc:
                heredoc = None
            continue
        s = line.strip()
        if s.startswith('#') and not prev.rstrip().endswith('\\'):
            found.append((n, s))
        m = re.search(r'<<-?\s*([\'"]?)(\w+)\1', line)
        if m:
            heredoc = m.group(2)
        prev = line
    return found


def line_comments(text, marker):
    return [(n, l.strip()) for n, l in enumerate(text.splitlines(), 1) if l.strip().startswith(marker)]


def yaml_comments(text):
    found, block, shell = [], None, False
    for n, line in enumerate(text.splitlines(), 1):
        s, indent = line.strip(), len(line) - len(line.lstrip(' '))
        if block is not None and s and indent <= block:
            block = None
        if block is not None:
            if shell and s.startswith('#'):
                found.append((n, s))
            continue
        if s.startswith('#'):
            found.append((n, s))
        m = re.match(r'^(\s*)(-\s+)?([\w.-]+):\s*[|>][-+0-9]*\s*$', line)
        if m:
            block, shell = len(m.group(1)), m.group(3) in ('run', 'script', 'shellScript')
    return found


SCANNERS = [(('*.swift',), swift_comments), (('*.js', '*.mjs', '*.cjs', '*.ts'), js_comments),
            (('*.py',), python_comments), (('*.sh',), shell_comments),
            (('*.xcconfig',), lambda t: line_comments(t, '//')), (('*.yml', '*.yaml'), yaml_comments)]


class NoCommentsTests(unittest.TestCase):
    def test_maintained_source_has_no_comments(self):
        offenders = []
        for patterns, scan in SCANNERS:
            for path in tracked(*patterns):
                text = path.read_text(errors='replace')
                if path.suffix in ('.js', '.mjs', '.ts') and re.match(r'\s*//\s*Generated', text):
                    continue
                for line, comment in scan(text):
                    if not KEEP.search(comment):
                        offenders.append(f'{path.relative_to(ROOT)}:{line}: {comment[:80]}')
        self.assertEqual(offenders, [], 'say it in names, types and tests instead of comments')

    def test_scanners_find_comments_and_skip_strings(self):
        swift = 'let a = "// no" + #"/* no "# + """\n  // no\n  """\nlet b = "\\(f("//"))" // yes\n/* yes */'
        self.assertEqual([c for _, c in swift_comments(swift)], ['// yes', '/* yes */'])
        js = "const r = /\\/\\//g; const t = `// no ${x /* yes */} //no`; const s = '// no'; a / b; // yes"
        self.assertEqual([c for _, c in js_comments(js)], ['/* yes */', '// yes'])
        self.assertEqual([c for _, c in python_comments('x = "# no"  # yes\n')], ['# yes'])
        self.assertEqual([c for _, c in shell_comments('a=1\n# yes\ncat <<EOF\n# no\nEOF\n')], ['# yes'])
        self.assertEqual([c for _, c in yaml_comments('a: 1\n# yes\nb: |\n  # no\nrun: |\n  # yes\n')], ['# yes', '# yes'])


if __name__ == '__main__':
    unittest.main()
