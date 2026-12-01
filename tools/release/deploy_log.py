#!/usr/bin/env python3
"""The record of service deploys, so anyone can see what went where, from which branch, by whom.

    deploy_log.py record TARGET SHA STATUS [--branch B] [--note N]     STATUS: started | ok | failed
    deploy_log.py recent [N]                                           the last N (default 5)

One JSON line per event in ~/.config/banana/deploys.jsonl ($BANANA_DEPLOY_LOG): every agent on
this Mac writes the same file. `who` is $BANANA_AGENT when an agent sets it, else the user.
"""
from __future__ import annotations

import argparse
import getpass
import json
import os
import sys
import time
from pathlib import Path

STATUSES = ("started", "ok", "failed")


def path() -> Path:
    return Path(os.environ.get("BANANA_DEPLOY_LOG") or Path.home() / ".config/banana/deploys.jsonl")


def record(target: str, revision: str, status: str, branch: str = "", note: str = "", now: float | None = None) -> dict:
    if status not in STATUSES:
        raise SystemExit(f"status is one of {', '.join(STATUSES)}")
    entry = {"at": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now or time.time())), "target": target,
             "revision": revision, "branch": branch, "who": os.environ.get("BANANA_AGENT") or getpass.getuser(),
             "status": status, "note": note}
    p = path(); p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("a") as handle:
        handle.write(json.dumps(entry) + "\n")
    return entry


def recent(count: int = 5) -> list[dict]:
    try:
        lines = path().read_text().splitlines()
    except OSError:
        return []
    out = []
    for line in lines:   # a damaged line is skipped before the last few are taken, so N valid ones come back
        try:
            out.append(json.loads(line))
        except ValueError:
            continue
    return out[-count:]


def show(entries: list[dict]) -> str:
    if not entries:
        return "  (no deploys recorded yet)"
    return "\n".join(f"  {e['at'][:16].replace('T', ' ')}  {e['target']:4}  {e['revision'][:8]}  {e['status']:7}  "
                     f"{e['who']}  {e.get('branch') or '-'}{('  ' + e['note']) if e.get('note') else ''}" for e in entries)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    r = sub.add_parser("record")
    r.add_argument("target"); r.add_argument("revision"); r.add_argument("status")
    r.add_argument("--branch", default=""); r.add_argument("--note", default="")
    s = sub.add_parser("recent"); s.add_argument("count", nargs="?", type=int, default=5)
    args = parser.parse_args(argv)
    if args.command == "record":
        record(args.target, args.revision, args.status, args.branch, args.note)
    else:
        print(show(recent(args.count)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
