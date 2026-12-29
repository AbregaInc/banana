import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import sys
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import urlopen

TOOLS = Path(__file__).resolve().parents[1]
ROLES = {
    "automatic-speech-recognition": ["stt"],
    "text-to-speech": ["tts"],
    "audio-to-audio": ["speech"],
    "audio-text-to-text": ["speech", "llm"],
    "text-generation": ["llm", "decision"],
    "image-text-to-text": ["vision", "llm"],
    "text-classification": ["decision"],
    "zero-shot-classification": ["decision"],
    "feature-extraction": ["retrieval"],
    "sentence-similarity": ["retrieval"],
    "audio-classification": ["audio"],
}


def feed(author):
    args = dict(author=author, sort="lastModified", direction=-1, limit=100,
                expand=["sha", "createdAt", "lastModified", "pipeline_tag", "gated", "tags"])
    seen = set()
    for _ in range(20):
        query = urlencode(args, doseq=True)
        with urlopen("https://huggingface.co/api/models?" + query, timeout=30) as response:
            raw = response.read(4 * 1024**2 + 1)
            if len(raw) > 4 * 1024**2:
                raise ValueError("publisher page too large")
            page = json.loads(raw)
            if not isinstance(page, list) or len(page) > args["limit"]:
                raise ValueError("publisher page size")
            link = response.headers.get("Link", "")
        if not page:
            raise ValueError("empty publisher feed")
        yield from page
        following = re.search(r'<([^>]+)>;\s*rel="next"', link)
        if not following:
            if len(page) == args["limit"]:
                raise ValueError("publisher window may be truncated")
            return
        cursor, = parse_qs(urlsplit(following[1]).query)["cursor"]
        if len(cursor) > 4096 or cursor in seen:
            raise ValueError("repeated publisher cursor")
        seen.add(cursor)
        args["cursor"] = cursor
    raise ValueError("publisher window truncated")


def scan(author, since):
    records = []
    try:
        page = feed(author)
        if not page:
            raise ValueError("empty publisher feed")
        seen = set()
        for item in page:
            if datetime.fromisoformat(item["lastModified"]) < since:
                break
            repo, revision = item["id"], item["sha"]
            if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo) or repo.split("/")[0].casefold() != author.casefold() or not re.fullmatch("[0-9a-f]{40}", revision):
                raise ValueError("invalid repository or revision")
            if (repo, revision) in seen:
                continue
            seen.add((repo, revision))
            pipeline = item.get("pipeline_tag")
            licenses = [tag[8:] for tag in item.get("tags", []) if tag.startswith("license:")]
            created = item.get("createdAt")
            recent = datetime.fromisoformat(created) >= since if created else None
            records.append(dict(repo=repo, revision=revision, modified=item["lastModified"], created=created,
                                newRepository=recent, gguf="gguf" in item.get("tags", []),
                                roles=ROLES.get(pipeline, ["triage"]), pipeline=pipeline,
                                licenses=licenses, gated=item.get("gated"),
                                url=f"https://huggingface.co/{repo}/tree/{revision}"))
        return records, None
    except Exception as error:
        return records, str(error)


def highlights(group):
    selected = []
    publishers = set()
    for item in sorted(group, key=lambda r: r["newRepository"] is not True):
        author = item["repo"].split("/")[0]
        if author not in publishers:
            selected.append(item)
            publishers.add(author)
    return (selected + [item for item in group if item not in selected])[:8]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("--days", type=int, choices=range(1, 91), default=7, metavar="1-90")
    args = parser.parse_args()
    authors = json.loads((TOOLS / "pi-evaluation/candidates.json").read_text())["discoveryAuthors"]
    now = datetime.now(timezone.utc)
    since = now - timedelta(days=args.days)
    records, errors = [], {}
    with ThreadPoolExecutor(max_workers=3) as pool:
        for author, (items, error) in zip(authors, pool.map(lambda name: scan(name, since), authors)):
            records.extend(items)
            if error:
                errors[author] = error
    records.sort(key=lambda item: item["modified"], reverse=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    encoded = json.dumps(dict(observed=now.isoformat(), since=since.isoformat(), authors=authors,
                              errors=errors, candidates=records), indent=2).encode()
    if len(encoded) > 8 * 1024**2:
        raise ValueError("publisher listing too large")
    with args.output.open("xb") as stream:
        stream.write(encoded)
    print(f"## {len(records)} model repository revisions in {args.days} days")
    print("Metadata only. Review revisions, licences and hardware fit before scheduling.")
    if errors:
        print("Incomplete feeds from " + ", ".join(errors))
    for role in ["GGUF"] + sorted({role for item in records for role in item["roles"]}):
        group = [item for item in records if (item["gguf"] if role == "GGUF" else role in item["roles"])]
        print(f"\n### {role} ({len(group)})")
        for item in highlights(group):
            print(f"- [{item['repo']}]({item['url']})")
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
