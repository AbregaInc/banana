#!/usr/bin/env python3
"""Problem reports: from the service to a case on this Mac (docs/design/PROBLEM-REPORTS.md).

    tools/reports/reports.py list                 new reports (not pulled yet), newest first
    tools/reports/reports.py list --all --limit 50
    tools/reports/reports.py pull [ID ...]        every new report, or these, into private/reports/<id>/
    tools/reports/reports.py spikes [--days 14]   automatic reports grouped by detector and signature
    tools/reports/reports.py mail-case ID [NAME]  a pulled mail report -> private/mail-render-corpus/NAME/
    tools/reports/reports.py anonymise CASE NAME  a private mail case -> tools/reports/mail-cases/NAME/
    tools/reports/reports.py ai-case ID           a pulled 👎 -> private/ai-evals/<id>.json
    tools/reports/reports.py ai-fixture NAME REVIEW.json  compile reviewed corrections for benchmark.py

Reads the service through wrangler with your own Cloudflare login (`npx wrangler login`): D1 for
the rows, R2 for the files. `--env beta` (the default) or `--env production`. Nothing pulled ever
enters the tree: private/ is ignored and the pre-push guard refuses a tracked file under it. Only
`anonymise` writes into the tree, after replacing every word, address and link, and it runs
tools/private-text-check.sh on what it wrote.
"""
import argparse
import hashlib
import html
import html.parser
import json
import os
import re
import urllib.parse
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / "Service"
PRIVATE = ROOT / "private"
PULLED = PRIVATE / "reports"
CORPUS = PRIVATE / "mail-render-corpus"
EVALS = PRIVATE / "ai-evals"
PUBLIC_CASES = ROOT / "tools/reports/mail-cases"
ENVS = {"beta": ("banana-service-beta", "banana-blobs-beta", ["--env", "beta"]),
        "production": ("banana-service", "banana-blobs", [])}
FILES = {"screenshot": "screenshot.jpg", "log": "log.txt", "stack": "stack.txt", "mail-html": "mail.html",
         "mail-prepared": "mail-prepared.json", "mail-plain": "mail.txt", "ai": "ai.json", "metrickit": "metrickit.json"}
ID = re.compile(r"^[A-Za-z0-9-]{8,64}$")


def wrangler(env, *args, capture=True):
    _, _, flags = ENVS[env]
    command = ["npx", "--yes", "wrangler", *args, *flags]
    result = subprocess.run(command, cwd=SERVICE, capture_output=capture, text=True)
    if result.returncode != 0:
        sys.exit(f"wrangler failed: {' '.join(args[:3])}\n{result.stderr[-2000:] if capture else ''}")
    return result.stdout


def query(env, sql):
    database, _, _ = ENVS[env]
    out = wrangler(env, "d1", "execute", database, "--remote", "--json", "--command", sql)
    data = json.loads(out[out.index("["):])
    return data[0].get("results", []) if data else []


def when(ms):
    return datetime.fromtimestamp(int(ms) / 1000, timezone.utc).strftime("%Y-%m-%d %H:%M")


def quote(value):
    return "'" + str(value).replace("'", "''") + "'"


# ---- list / pull ----

def cmd_list(a):
    where = "" if a.all else "WHERE pulled_at IS NULL"
    rows = query(a.env, f"""SELECT id, received_at, kind, detector, signature, rating, platform, variant, version, page,
                                   substr(COALESCE(note, ''), 1, 60) AS note FROM problem_reports {where}
                            ORDER BY received_at DESC LIMIT {int(a.limit)}""")
    for r in rows:
        what = r["detector"] or r["rating"] or "report"
        print(printable(f"{r['id']}  {when(r['received_at'])}  {r['kind']:<7} {what:<15} {r['platform']}/{r['variant']} {r['version']:<10} "
                        f"{r['page']:<9} {(r['signature'] or r['note'] or '')[:60]}"))
    if not rows:
        print("Nothing new." if not a.all else "No reports.")


def cmd_pull(a):
    _, bucket, _ = ENVS[a.env]
    ids = a.ids or [r["id"] for r in query(a.env, "SELECT id FROM problem_reports WHERE pulled_at IS NULL ORDER BY received_at")]
    for report in ids:
        if not ID.match(report):
            sys.exit(f"not a report id: {report}")
        rows = query(a.env, f"SELECT * FROM problem_reports WHERE id = {quote(report)}")
        if not rows:
            print(f"{report}: not on the service")
            continue
        row = rows[0]
        for key in ("numbers", "context", "attachments"):
            row[key] = json.loads(row[key] or "{}")
        folder = PULLED / report
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "report.json").write_text(json.dumps(row, indent=2, ensure_ascii=False) + "\n")
        for attachment in row["attachments"]:
            name = attachment["name"]
            target = folder / FILES.get(name, name)
            generation = row.get("object_generation")
            key = f"{report}/{generation}/{name}" if generation else f"{report}/{name}"
            wrangler(a.env, "r2", "object", "get", f"{bucket}/reports/{key}", "--remote", "--file", str(target))
        query(a.env, f"UPDATE problem_reports SET pulled_at = {int(time.time() * 1000)} WHERE id = {quote(report)}")
        print(f"{report}: {row['kind']} {row.get('detector') or ''} -> {folder.relative_to(ROOT)}")


# ---- spikes ----

def cmd_spikes(a):
    since = int((time.time() - a.days * 86400) * 1000)
    rows = query(a.env, f"""SELECT detector, COALESCE(signature, '') AS signature, COUNT(*) AS n,
                                   MIN(received_at) AS first, MAX(received_at) AS last,
                                   GROUP_CONCAT(DISTINCT version) AS versions, GROUP_CONCAT(DISTINCT platform) AS platforms,
                                   MAX(id) AS example
                            FROM problem_reports WHERE kind = 'spike' AND received_at >= {since}
                            GROUP BY detector, signature ORDER BY n DESC LIMIT 100""")
    if not rows:
        return print(f"No spikes in {a.days} days.")
    by = defaultdict(list)
    for r in rows:
        by[r["detector"]].append(r)
    for detector, group in sorted(by.items(), key=lambda kv: -sum(r["n"] for r in kv[1])):
        print(printable(f"\n{detector}  ({sum(r['n'] for r in group)})").replace("\ufffd", "\n", 1))
        for r in group:
            print(printable(f"  {r['n']:>4}  {r['signature'][:70]:<70}  {when(r['first'])} … {when(r['last'])}  "
                            f"{r['versions']}  {r['platforms']}  e.g. {r['example']}"))


# ---- mail ----

def pulled(report):
    folder = PULLED / report
    if not (folder / "report.json").exists():
        sys.exit(f"{report} isn't pulled: tools/reports/reports.py pull {report}")
    return folder, json.loads((folder / "report.json").read_text())


def restore_inline_image_sources(source):
    """Legacy reports contain viewer URLs, not the original MIME image sources.

    Restore only quoted img src attributes from our own viewer scheme; keep every
    other byte of markup and escape decoded content IDs as attribute data.
    """
    tags = re.compile(r"<img\b(?:[^\"'<>]|\"[^\"]*\"|'[^']*')*>", re.I)
    attributes = re.compile(r"(\s+)([^\s=/>]+)(\s*=\s*)([\"'])(.*?)\4", re.S)
    prefix = "banana-mail-image://message/"

    def attribute(match):
        if match[2].lower() != "src" or not match[5].lower().startswith(prefix):
            return match[0]
        value = "cid:" + urllib.parse.unquote(match[5][len(prefix):])
        return match[1] + match[2] + match[3] + match[4] + html.escape(value, quote=True) + match[4]

    return tags.sub(lambda tag: attributes.sub(attribute, tag[0]), source)


def cmd_mail_case(a):
    folder, row = pulled(a.id)
    if not (folder / "mail.html").exists():
        sys.exit(f"{a.id} carries no message HTML (Email was off, or the message had none).")
    name = a.name or f"report-{a.id[:8].lower()}"
    case = CORPUS / name
    case.mkdir(parents=True, exist_ok=True)
    (case / "input.html").write_text(restore_inline_image_sources((folder / "mail.html").read_text()))
    if (folder / "mail.txt").exists():
        (case / "input.txt").write_bytes((folder / "mail.txt").read_bytes())
    if (folder / "mail-prepared.json").exists():
        (case / "reported-prepared.json").write_bytes((folder / "mail-prepared.json").read_bytes())
    if (folder / "screenshot.jpg").exists():
        (case / "reported-screenshot.jpg").write_bytes((folder / "screenshot.jpg").read_bytes())
    expect = case / "expect.json"
    if not expect.exists():
        expect.write_text(json.dumps({
            "source": f"report {a.id}", "version": row["version"], "note": row.get("note") or "",
            "preparerVersion": row["context"].get("preparerVersion"),
            "contains": [], "absent": [],
        }, indent=2, ensure_ascii=False) + "\n")
    print(f"{case.relative_to(ROOT)}: write what should and shouldn't show in expect.json, fix, then run "
          "MailRenderCorpusTests (it reads private/ when it is there).")


WORD = re.compile(r"[^\W\d_]+|\d+", re.UNICODE)
FILLER = ("plan week note day time list item place team book open move send read meet call walk lunch "
          "garden river stone paper window table chair music light green blue small large early later").split()


def stand_in(word):
    """The same word always becomes the same stand-in of a similar length and case."""
    if word.isdigit():
        digest = int(hashlib.sha256(word.encode()).hexdigest(), 16)
        return str(digest)[: len(word)].rjust(len(word), "4")
    digest = int(hashlib.sha256(word.lower().encode()).hexdigest(), 16)
    choices = [w for w in FILLER if abs(len(w) - len(word)) <= 1] or FILLER
    out = choices[digest % len(choices)]
    if word.isupper() and len(word) > 1:
        return out.upper()
    if word[:1].isupper():
        return out.capitalize()
    return out


def anonymise_text(text):
    text = re.sub(r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}", "noor@plan.example", text)
    text = re.sub(r"https?://\S+", "https://plan.example/link", text)
    return WORD.sub(lambda m: m.group(0) if m.group(0) in ("noor", "plan", "example", "https", "link") else stand_in(m.group(0)), text)


# Class names the renderer reads (MailHTMLPreparer); every other class name becomes a stand-in, since a
# sender's class names say who sent it ("brand_logo_small").
MEANINGFUL_CLASSES = {"mcnpreviewtext", "gmail_attr", "gmail_quote", "moz-cite-prefix", "yahoo_quoted"}


def class_stand_in(name):
    if name.lower() in MEANINGFUL_CLASSES:
        return name
    return "c-" + hashlib.sha256(name.encode()).hexdigest()[:8]


def anonymise_css(css):
    css = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
    css = re.sub(r"url\([^)]*\)", "url(https://plan.example/picture.png)", css)
    # Quoted strings (content: "...", a named font) and font families say who sent it.
    css = re.sub(r"font-family\s*:[^;}]*", "font-family: sans-serif", css, flags=re.I)
    css = re.sub(r'"[^"]*"|\'[^\']*\'', '"x"', css)
    return re.sub(r"\.(-?[A-Za-z_][\w-]*)", lambda m: "." + class_stand_in(m.group(1)), css)


def printable(value):
    """Text from an anonymous report as the terminal should show it: control and format characters
    (escape sequences, bidirectional overrides) become a visible mark instead of acting."""
    return re.sub(r"[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]", "\ufffd", str(value))


# An attribute value from KEEP stays only when it is layout, never words: numbers, sizes and hex
# colours, a language code, or one of a few layout keywords.
LAYOUT_VALUE = re.compile(r"^(?:[#0-9A-Fa-f%.,\s-]{0,64}|[a-z]{2,3}(?:-[A-Za-z]{2,4})?|"
                          r"(?i:left|right|center|centre|top|middle|bottom|baseline|justify|ltr|rtl|auto|none|presentation|"
                          r"transparent|white|black|red|blue|green|gray|grey|silver|text/css|text/html|text/plain))$")
# Tag names: HTML's and Office's own (o:p, v:shape); any other name becomes span.
HTML_TAGS = set("""a abbr address b bdi bdo big blockquote body br caption center cite code col colgroup dd del div dl dt em
    font footer h1 h2 h3 h4 h5 h6 head header hr html i img ins kbd li link main meta nav ol p pre q s samp section small
    span strike strong style sub sup table tbody td tfoot th thead title tr tt u ul wbr script noscript button label
    input form select option textarea picture source figure figcaption map area""".split())
OFFICE_TAG = re.compile(r"^(o|v|w|m):[a-z]{1,24}$", re.I)


def tag_name(tag):
    return tag if tag.lower() in HTML_TAGS or OFFICE_TAG.match(tag) else "span"


class Anonymiser(html.parser.HTMLParser):
    """Keeps the markup (tags, structure, style, class) and replaces what is the sender's: text,
    links, picture sources, alt and title text, comments."""
    KEEP = {"style", "class", "width", "height", "align", "valign", "bgcolor", "color", "border", "cellpadding",
            "cellspacing", "role", "dir", "colspan", "rowspan", "type", "face", "size", "lang"}

    def __init__(self):
        super().__init__(convert_charrefs=False)
        self.out = []
        self.links = 0
        self.pictures = {}
        self.pages = {}
        self.raw = None

    def attrs(self, attrs):
        parts = []
        for key, value in attrs:
            if value is None:
                # A bare attribute name can carry the sender's words too: only the kept ones stay.
                if key in self.KEEP:
                    parts.append(key)
                continue
            if key in ("href",):
                if value.startswith("mailto:"):
                    value = "mailto:noor@plan.example"
                else:
                    # The same page keeps one stand-in (with its variants apart), so a picture and the
                    # words beside it that go to one place still do.
                    split = urllib.parse.urlsplit(value.strip())
                    page = (split.netloc.lower(), split.path)
                    if page not in self.pages:
                        self.links += 1
                        self.pages[page] = (self.links, {})
                    number, variants = self.pages[page]
                    variant = variants.setdefault(value, len(variants))
                    value = f"https://plan.example/link-{number}" + (f"?v={variant}" if variant else "")
            elif key in ("src", "background"):
                # One stand-in per picture, so a picture repeated stays repeated and two stay two.
                number = self.pictures.setdefault(value, len(self.pictures) + 1)
                value = f"cid:picture-{number}" if value.startswith("cid:") else f"https://plan.example/picture-{number}.png"
            elif key in ("alt", "title", "aria-label"):
                value = anonymise_text(value)
            elif key == "class":
                value = " ".join(class_stand_in(name) for name in value.split())
            elif key == "style":
                value = anonymise_css(value)
            elif key == "face":
                value = "sans-serif"
            elif key not in self.KEEP:
                continue
            elif not LAYOUT_VALUE.match(value):
                continue
            parts.append(f'{key}="{html.escape(value, quote=True)}"')
        return (" " + " ".join(parts)) if parts else ""

    def handle_starttag(self, tag, attrs):
        tag = tag_name(tag)
        self.out.append(f"<{tag}{self.attrs(attrs)}>")
        if tag in ("style", "script"):
            self.raw = tag

    def handle_startendtag(self, tag, attrs):
        tag = tag_name(tag)
        self.out.append(f"<{tag}{self.attrs(attrs)} />")

    def handle_endtag(self, tag):
        tag = tag_name(tag)
        self.raw = None if tag == self.raw else self.raw
        self.out.append(f"</{tag}>")

    def handle_data(self, data):
        # Style sheets stay (layout is the point), with any URL in them replaced; scripts go.
        if self.raw == "style":
            self.out.append(anonymise_css(data))
        elif self.raw == "script":
            pass
        else:
            self.out.append(anonymise_text(data))

    # A reference that stands for a letter or digit is the sender's text spelled another way: it
    # becomes a stand-in letter. Spaces and punctuation (&nbsp;, &amp;) stay as they are.
    def reference(self, written):
        if self.raw == "script":
            return
        char = html.unescape(written)
        if char == written:
            return   # not a reference HTML knows
        self.out.append("x" if any(c.isalnum() for c in char) else written)

    def handle_entityref(self, name):
        self.reference(f"&{name};")

    def handle_charref(self, name):
        self.reference(f"&#{name};")

    def handle_comment(self, data):
        pass

    def handle_decl(self, decl):
        if decl.lower().startswith("doctype"):
            self.out.append("<!DOCTYPE html>")


def cmd_anonymise(a):
    case = Path(a.case) if Path(a.case).exists() else CORPUS / a.case
    if not (case / "input.html").exists():
        sys.exit(f"no input.html in {case}")
    if not re.match(r"^[a-z0-9-]{3,60}$", a.name):
        sys.exit("name: lowercase words and dashes")
    target = PUBLIC_CASES / a.name
    if target.exists():
        sys.exit(f"{target.relative_to(ROOT)} already exists")
    parser = Anonymiser()
    parser.feed(case.joinpath("input.html").read_text(errors="replace"))
    parser.close()
    target.mkdir(parents=True)
    (target / "input.html").write_text("".join(parser.out))
    expect = json.loads((case / "expect.json").read_text()) if (case / "expect.json").exists() else {}
    public = {"source": "synthetic, anonymised from a report", "note": anonymise_text(expect.get("note", "")),
              "contains": [anonymise_text(t) for t in expect.get("contains", [])],
              "absent": [anonymise_text(t) for t in expect.get("absent", [])]}
    for key in ("blocksAtMost", "tables", "itemsAtLeast", "picturesAtMost", "describedLinkedPicturesAtMost", "blankLinksAtMost"):
        if key in expect:
            public[key] = expect[key]
    (target / "expect.json").write_text(json.dumps(public, indent=2, ensure_ascii=False) + "\n")
    check = subprocess.run([str(ROOT / "tools/private-text-check.sh"), str(target)], capture_output=True, text=True)
    if check.returncode != 0:
        print(check.stdout + check.stderr)
        sys.exit(f"{target.relative_to(ROOT)} still holds private text (or the deny list is missing): "
                 "edit it or delete it; don't commit it as it is.")
    print(f"{target.relative_to(ROOT)}: read it through before committing; MailRenderCorpusTests runs it.")


# ---- AI ----

def cmd_ai_case(a):
    folder, row = pulled(a.id)
    if not (folder / "ai.json").exists():
        sys.exit(f"{a.id} carries no answer.")
    answer = json.loads((folder / "ai.json").read_text())
    EVALS.mkdir(parents=True, exist_ok=True)
    case = EVALS / f"{a.id}.json"
    case.write_text(json.dumps({
        "id": f"report-{a.id[:8].lower()}",
        "source": f"report {a.id}", "version": row["version"], "model": answer.get("model"),
        "note": row.get("note") or "",
        "prompt": answer.get("prompt"),
        "history": answer.get("messages", [])[:-1],
        "reportedAnswer": answer.get("answer"),
        "reportedTools": [{"request": json.loads(t["request"]) if t["request"].startswith("{") else t["request"],
                           "result": t["result"][:2000]} for t in answer.get("tools", [])],
        # What a right answer does: fill in before it gates anything.
        "expected": {"tool": None, "arguments": {}, "textIncludes": "", "textExcludes": []},
    }, indent=2, ensure_ascii=False) + "\n")
    print(f"{case.relative_to(ROOT)}: fill in `expected`, then add it to the eval run "
          "(tools/pi-evaluation; real data stays in private/).")



def reviewed_ai_fixture(review, templates):
    template_by_id = {case["id"]: case for case in templates["cases"]}
    cases = []
    seen = set()
    for entry in review:
        if entry.get("approved") is not True:
            continue
        case_id = entry.get("id", "")
        if not re.fullmatch(r"[a-z][a-z0-9-]{2,63}", case_id) or case_id in seen:
            raise ValueError("Invalid or duplicate reviewed case identifier")
        seen.add(case_id)
        if entry.get("domain") not in {"mail", "calendar"}:
            raise ValueError("Use mail or calendar for a reviewed case")
        if not isinstance(entry.get("reason"), str) or not entry["reason"].strip():
            raise ValueError("A reviewed correction needs a reason")
        template = template_by_id.get(entry.get("template"))
        if template is None:
            raise ValueError("Choose an existing inference request template")
        messages = entry.get("messages")
        if not isinstance(messages, list) or not messages or len(messages) > 20:
            raise ValueError("Use 1 to 20 reviewed messages")
        if any(not isinstance(m, dict) or set(m) != {"role", "text"}
               or m["role"] not in {"user", "assistant"} or not isinstance(m["text"], str)
               or not m["text"].strip() or len(m["text"]) > 4000 for m in messages):
            raise ValueError("Use reviewed user and assistant messages with text only")
        if messages[-1]["role"] != "user":
            raise ValueError("The final message must be the request under test")
        expected = entry.get("expected", {})
        if not isinstance(expected, dict) or "tool" not in expected or set(expected) - {"tool", "arguments", "textIncludes", "textExcludes"}:
            raise ValueError("Choose an explicit expected tool or a reply contract")
        arguments = expected.get("arguments", {})
        include = expected.get("textIncludes", "")
        exclude = expected.get("textExcludes", [])
        if not isinstance(arguments, dict) or not isinstance(include, str) or not isinstance(exclude, list) or any(
            not isinstance(value, str) or not value.strip() for value in exclude
        ):
            raise ValueError("Invalid expected arguments or reply text checks")
        request = dict(template["request"], messages=messages)
        tool = expected["tool"]
        if tool is None:
            if not include.strip() or arguments:
                raise ValueError("A reply contract needs an observable expected phrase")
        else:
            schema = next((item["parameters"] for item in request["tools"] if item["name"] == tool), None)
            if schema is None or set(arguments) - set(schema.get("properties", {})):
                raise ValueError("Expected tool and arguments must exist in the template")
            if include or exclude:
                raise ValueError("Use a separate reply case to check answer text")
        cases.append({
            "id": case_id, "module": entry["domain"], "reason": entry["reason"], "reviewed": True,
            "expected": dict(expected, arguments=arguments),
            "request": request,
        })
    if not cases:
        raise ValueError("No approved cases")
    return {"version": 1, "scope": "Reviewed Mail and Calendar feedback contracts. Inference only.", "cases": cases}


def cmd_ai_fixture(a):
    if not re.fullmatch(r"[a-z][a-z0-9-]{2,63}", a.name):
        sys.exit("Use a short lowercase fixture name.")
    reviews = json.loads(a.review.read_text())
    templates = json.loads((ROOT / "tools/pi-evaluation/cases.json").read_text())
    try:
        fixture = reviewed_ai_fixture(reviews, templates)
    except (TypeError, ValueError) as error:
        sys.exit(str(error))
    folder = EVALS / "reviewed"
    folder.mkdir(parents=True, exist_ok=True)
    output = folder / (a.name + ".json")
    with open(output, "x", encoding="utf-8", opener=lambda path, flags: os.open(path, flags, 0o600)) as file:
        json.dump(fixture, file, ensure_ascii=False, indent=2)
        file.write("\n")
    print(f"{output.relative_to(ROOT)}: {len(fixture['cases'])} approved inference contracts")

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--env", choices=ENVS, default="beta")
    sub = p.add_subparsers(dest="command", required=True)
    s = sub.add_parser("list"); s.add_argument("--all", action="store_true"); s.add_argument("--limit", type=int, default=30)
    s.set_defaults(run=cmd_list)
    s = sub.add_parser("pull"); s.add_argument("ids", nargs="*"); s.set_defaults(run=cmd_pull)
    s = sub.add_parser("spikes"); s.add_argument("--days", type=int, default=14); s.set_defaults(run=cmd_spikes)
    s = sub.add_parser("mail-case"); s.add_argument("id"); s.add_argument("name", nargs="?"); s.set_defaults(run=cmd_mail_case)
    s = sub.add_parser("anonymise"); s.add_argument("case"); s.add_argument("name"); s.set_defaults(run=cmd_anonymise)
    s = sub.add_parser("ai-case"); s.add_argument("id"); s.set_defaults(run=cmd_ai_case)
    s = sub.add_parser("ai-fixture"); s.add_argument("name"); s.add_argument("review", type=Path); s.set_defaults(run=cmd_ai_fixture)
    a = p.parse_args()
    a.run(a)


if __name__ == "__main__":
    main()
