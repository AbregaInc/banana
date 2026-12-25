"""Source rules that need no prose: no code comments, compiles take the build lock, dot-free
@AppStorage keys, agent docs link to real files, a page's … menu is a PageMenu.

  python3 tools/source_rules.py --staged   # what is about to be committed (the pre-commit hook)
  python3 tools/source_rules.py --all      # every tracked file in the working tree
"""
from fnmatch import fnmatch
import io
from pathlib import Path
import re
import subprocess
import sys
import tokenize

ROOT = Path(__file__).resolve().parents[1]
KEEP = re.compile(r'swift-tools-version|swiftlint:|swift-format-ignore|Copyright|SPDX|@license|^/\*!|eslint|@ts-|'
                  r'prettier-ignore|biome-ignore|istanbul|c8 ignore|@vite-ignore|webpack|[@#]__PURE__|<reference|'
                  r'sourceMappingURL|@jsx|^/\*\s*global\s|^#!|coding[:=]|type:|noqa|pragma|pylint|fmt:|isort|'
                  r'pyright|mypy|shellcheck|yamllint')
EXCLUDED_PREFIXES = ('docs/', 'Mockups/', 'Service/public/app/assets/vendor/', 'Banana/Pi/Resources/', 'Config/Generated/')
AGENT_DOCS = ('AGENTS.md', 'docs/agents/OPERATIONS.md')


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


def swift_code_only(text):
    out, i, stack = [], 0, [('code', 0)]
    while i < len(text):
        mode, info = stack[-1]
        if mode == 'code':
            if text.startswith('//', i) or text.startswith('/*', i):
                end = comment_end(text, i)
                out.append('\n' * text.count('\n', i, end))
                i = end
                continue
            m = re.match(r'(#*)("""|")', text[i:i + 12])
            if m and (m.group(1) or text[i] == '"'):
                hashes, quote = len(m.group(1)), m.group(2)
                stack.append(('string', (quote, hashes)))
                out.append(' ' * m.end())
                i += m.end()
                continue
            if text[i] == '(' and info:
                stack[-1] = ('code', info + 1)
            elif text[i] == ')' and info:
                if info == 1:
                    stack.pop()
                else:
                    stack[-1] = ('code', info - 1)
            out.append(text[i])
            i += 1
        else:
            quote, hashes = info
            close = quote + '#' * hashes
            escape = '\\' + '#' * hashes
            if text.startswith(close, i):
                stack.pop()
                out.append(' ' * len(close))
                i += len(close)
            elif text.startswith(escape + '(', i):
                stack.append(('code', 1))
                out.append(' ' * (len(escape) + 1))
                i += len(escape) + 1
            elif text.startswith(escape, i):
                out.append(' ' * (len(escape) + 1))
                i += len(escape) + 1
            else:
                out.append('\n' if text[i] == '\n' else ' ')
                i += 1
    return ''.join(out)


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


SCRIPT_METADATA = re.compile(r'^# /// (?P<type>[a-zA-Z0-9-]+)$\s(?P<content>(^#(| .*)$\s)+)^# ///$', re.MULTILINE)


def python_comments(text):
    metadata = {line for block in SCRIPT_METADATA.finditer(text)
                for line in range(text.count('\n', 0, block.start()) + 1, text.count('\n', 0, block.end()) + 2)}
    return [(t.start[0], t.string) for t in tokenize.generate_tokens(io.StringIO(text).readline)
            if t.type == tokenize.COMMENT and t.start[0] not in metadata]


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

COMPILING = re.compile(r"""(?<![\w-])['"]?xcodebuild['"]?(?![\w(-])(?!\s*-version)""")
NOT_COMPILING = ('test-without-building', '-xctestrun', 'pgrep', '-version', '-exportArchive')
INVOKED = ('-project', '-workspace', 'build_args')
LOCKED = ('xcode-lock', 'banana_xcode', '_bx_lock')


def scanner_for(rel):
    if rel.startswith(EXCLUDED_PREFIXES) or rel.endswith('.gen.js'):
        return None
    name = rel.rsplit('/', 1)[-1]
    return next((scan for patterns, scan in SCANNERS if any(fnmatch(name, p) for p in patterns)), None)


def comment_findings(rel, text):
    scan = scanner_for(rel)
    if scan is None or (rel.endswith(('.js', '.mjs', '.ts')) and re.match(r'\s*//\s*Generated', text)):
        return []
    try:
        found = scan(text)
    except (tokenize.TokenError, SyntaxError, IndentationError):
        return []
    return [f'{rel}:{line}: comment {comment[:80]!r}' for line, comment in found if not KEEP.search(comment)]


def lock_findings(rel, text):
    if not rel.startswith('tools/') or not rel.endswith(('.sh', '.py')) or rel.endswith('/config.sh') \
            or rel.startswith('tools/tests/') or rel == 'tools/source_rules.py':
        return []
    lines, found = text.splitlines(), []
    for i, line in enumerate(lines):
        if not COMPILING.search(line.split('#', 1)[0]):
            continue
        statement = ' '.join(lines[max(0, i - 3):i + 4])
        if not any(w in statement for w in INVOKED) or any(w in statement for w in NOT_COMPILING + LOCKED):
            continue
        found.append(f'{rel}:{i + 1}: compile without the build lock (use banana_xcode or tools/agents/xcode-lock.sh)')
    return found


def app_storage_findings(rel, text):
    if not rel.endswith('.swift'):
        return []
    return [f'{rel}:{n}: dotted @AppStorage key' for n, line in enumerate(text.splitlines(), 1)
            if re.search(r'@AppStorage\(\s*"[^"]*\.[^"]*"', line)]


def doc_link_findings(rel, text, exists):
    if rel not in AGENT_DOCS:
        return []
    base, missing = rel.rsplit('/', 1)[0] if '/' in rel else '', []
    for target in re.findall(r'\]\(([^)#\s]+)', text):
        path = str(Path(base, target)) if base else target
        if '://' not in target and not exists(path):
            missing.append(f'{rel}: link to missing {target}')
    for target in re.findall(r'`((?:docs|tools)/[^`\s]+)`', text):
        path = target.split(' ')[0].rstrip('/')
        if '<' not in path and '*' not in path and not exists(path):
            missing.append(f'{rel}: mentions missing {path}')
    return missing


APP_SOURCES = ('Banana/', 'BananaMac/', 'Shared/')
ROW_MENUS = ('.accessibilityLabel("Actions for', '"mealInbox.more"', '"mealReview.more"', '"foodText.itemMenu"')


def closing_brace(text, start):
    depth = 0
    for i in range(start, len(text)):
        if text[i] == '{':
            depth += 1
        elif text[i] == '}':
            depth -= 1
            if depth == 0:
                return i
    return len(text)


def page_menu_findings(rel, text):
    if not rel.endswith('.swift') or not rel.startswith(APP_SOURCES):
        return []
    found = []
    for menu in re.finditer(r'(?<![\w.])Menu\s*\{', text):
        items_end = closing_brace(text, menu.end() - 1)
        label = re.match(r'\s*label:\s*\{', text[items_end + 1:])
        if not label:
            continue
        label_start = items_end + 1 + label.end() - 1
        label_end = closing_brace(text, label_start)
        if 'systemName: "ellipsis' not in text[label_start:label_end]:
            continue
        modifiers = []
        for line in text[label_end + 1:].splitlines()[1:]:
            if not line.strip().startswith(('.', '#')):
                break
            modifiers.append(line)
        if any(marker in '\n'.join(modifiers) for marker in ROW_MENUS):
            continue
        found.append(f'{rel}:{text.count(chr(10), 0, menu.start()) + 1}: a page\'s … menu is a PageMenu, '
                     'so it ends with Report a Problem')
    return found


MODERN_URL_TARGETS = (
    'Shared/',
    'Packages/',
    'PerformanceInfrastructure/',
    'PerformanceHarness/',
    'BananaWatch/',
    'Banana/',
    'BananaTests/',
    'BananaUITests/',
    'BananaMacReleaseUITests/',
    'BananaMacUITests/',
    'BananaNativePerformanceUITests/',
)
LEGACY_URL_PATH_COMPONENT = re.compile(r'\.append(?:ing)?PathComponent\s*\(')
LEGACY_FILE_URL_WITH_PATH = re.compile(r'\bURL(?:\.init)?\s*\(\s*fileURLWithPath\s*:')
LEGACY_URL_PATH_READ = re.compile(r'\b([A-Za-z_]\w*)[?!]?\.path\b(?!\s*\()')
URL_TYPE_BINDING = re.compile(r'\b([A-Za-z_]\w*)\s*:\s*(?:Foundation\.)?URL\b')
URL_VALUE_BINDING = re.compile(
    r'\b(?:let|var)\s+([A-Za-z_]\w*)\s*=\s*(?:(?:Foundation\.)?URL(?:\.init)?\s*\('
    r'|[\w.?!]+\.appending(?:PathComponent)?\s*\()'
)
URL_SCOPE = re.compile(r'\bfunc\s+\w+|(?:^|\n)\s*init\s*\(')


def url_path_findings(rel, text):
    if not rel.endswith('.swift') or not rel.startswith(MODERN_URL_TARGETS):
        return []
    if not any(rule.search(text) for rule in (LEGACY_URL_PATH_COMPONENT, LEGACY_FILE_URL_WITH_PATH, LEGACY_URL_PATH_READ)):
        return []
    code = swift_code_only(text)
    found = []
    for m in LEGACY_URL_PATH_COMPONENT.finditer(code):
        line = code.count('\n', 0, m.start()) + 1
        found.append(f'{rel}:{line}: deprecated appendingPathComponent(_:) (use appending(path:directoryHint:))')
    for m in LEGACY_FILE_URL_WITH_PATH.finditer(code):
        line = code.count('\n', 0, m.start()) + 1
        found.append(f'{rel}:{line}: deprecated URL(fileURLWithPath:) (use URL(filePath:directoryHint:))')
    for m in LEGACY_URL_PATH_READ.finditer(code):
        scope_start = max((d.start() for d in URL_SCOPE.finditer(code, 0, m.start())), default=0)
        scope = code[scope_start:m.start()]
        if m.group(1) not in URL_TYPE_BINDING.findall(scope) + URL_VALUE_BINDING.findall(scope):
            continue
        line = code.count('\n', 0, m.start()) + 1
        found.append(f'{rel}:{line}: deprecated URL.path (use path(percentEncoded: false))')
    return found


COLOR_INIT_TARGETS = (
    'Banana/',
    'BananaMac/',
    'BananaWidget/',
    'BananaWatch/',
    'BananaWatchWidget/',
    'Shared/',
)
PLATFORM_COLOR_PROPERTIES = frozenset({
    'label', 'secondaryLabel', 'tertiaryLabel', 'quaternaryLabel', 'quinaryLabel',
    'systemFill', 'secondarySystemFill', 'tertiarySystemFill', 'quaternarySystemFill', 'quinarySystemFill',
    'placeholderText', 'tintColor',
    'systemBackground', 'secondarySystemBackground', 'tertiarySystemBackground',
    'systemGroupedBackground', 'secondarySystemGroupedBackground', 'tertiarySystemGroupedBackground',
    'separator', 'opaqueSeparator', 'link', 'darkText', 'lightText',
    'systemRed', 'systemGreen', 'systemBlue', 'systemOrange', 'systemYellow', 'systemPink',
    'systemPurple', 'systemTeal', 'systemIndigo', 'systemBrown', 'systemMint', 'systemCyan',
    'systemGray', 'systemGray2', 'systemGray3', 'systemGray4', 'systemGray5', 'systemGray6',
    'labelColor', 'secondaryLabelColor', 'tertiaryLabelColor', 'quaternaryLabelColor',
    'textColor', 'placeholderTextColor', 'selectedTextColor', 'textBackgroundColor',
    'selectedTextBackgroundColor', 'keyboardFocusIndicatorColor',
    'unemphasizedSelectedTextColor', 'unemphasizedSelectedTextBackgroundColor',
    'linkColor', 'separatorColor', 'selectedContentBackgroundColor',
    'unemphasizedSelectedContentBackgroundColor', 'selectedMenuItemTextColor',
    'gridColor', 'headerTextColor', 'alternatingContentBackgroundColors',
    'controlAccentColor', 'controlColor', 'controlBackgroundColor', 'controlTextColor',
    'disabledControlTextColor', 'selectedControlColor', 'selectedControlTextColor',
    'alternateSelectedControlTextColor', 'scrubberTexturedBackground',
    'windowBackgroundColor', 'windowFrameTextColor', 'underPageBackgroundColor',
    'findHighlightColor', 'highlightColor', 'shadowColor',
})
LEGACY_COLOR_DOT_INIT = re.compile(r'(?<![\w.])(?:SwiftUI\.)?Color(?:\.init)?\s*\(\s*\.([A-Za-z_]\w*)(?=\s*[.)])')
LEGACY_COLOR_TYPE_INIT = re.compile(r'(?<![\w.])(?:SwiftUI\.)?Color(?:\.init)?\s*\(\s*(UIColor|NSColor)\b')


def color_init_findings(rel, text):
    if not rel.endswith('.swift') or not rel.startswith(COLOR_INIT_TARGETS):
        return []
    if not any(rule.search(text) for rule in (LEGACY_COLOR_DOT_INIT, LEGACY_COLOR_TYPE_INIT)):
        return []
    code = swift_code_only(text)
    found = []
    for m in LEGACY_COLOR_DOT_INIT.finditer(code):
        if m.group(1) not in PLATFORM_COLOR_PROPERTIES:
            continue
        line = code.count('\n', 0, m.start()) + 1
        found.append(f'{rel}:{line}: deprecated Color(_:) (use Color(uiColor:) or Color(nsColor:))')
    for m in LEGACY_COLOR_TYPE_INIT.finditer(code):
        line = code.count('\n', 0, m.start()) + 1
        label = 'uiColor' if m.group(1) == 'UIColor' else 'nsColor'
        found.append(f'{rel}:{line}: deprecated Color(_:) (use Color({label}:))')
    return found


def findings(rel, text, exists):
    return comment_findings(rel, text) + lock_findings(rel, text) + app_storage_findings(rel, text) \
        + doc_link_findings(rel, text, exists) + page_menu_findings(rel, text) + url_path_findings(rel, text) \
        + color_init_findings(rel, text)


def git(*args):
    return subprocess.run(['git', *args], cwd=ROOT, check=True, capture_output=True).stdout


def staged():
    names = [n for n in git('diff', '--cached', '--name-only', '-z', '--diff-filter=ACMR').decode().split('\0') if n]
    index = set(n for n in git('ls-files', '-z').decode().split('\0') if n)
    dirs = {str(Path(n).parent) for n in index}
    exists = lambda p: p in index or p.rstrip('/') in dirs
    out = []
    for rel in names:
        out += findings(rel, git('show', f':{rel}').decode('utf-8', 'replace'), exists)
    return out


def everything():
    out = []
    for rel in (n for n in git('ls-files', '-z').decode().split('\0') if n):
        path = ROOT / rel
        if path.is_file() and (scanner_for(rel) or rel in AGENT_DOCS or rel.startswith('tools/')):
            out += findings(rel, path.read_text(errors='replace'), lambda p: (ROOT / p).exists())
    return out


if __name__ == '__main__':
    problems = staged() if '--staged' in sys.argv else everything()
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print('Source rules: say it in names, types and tests, not comments.', file=sys.stderr)
    sys.exit(1 if problems else 0)
