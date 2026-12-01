#!/usr/bin/env python3
"""Where a service deploy may come from.

    deploy_guard.py check TARGET --head SHA --live SHA --main REF [--hotfix] [--replace-baseline]

Prints what is wrong, one problem a line, and exits 1; exits 0 (printing any note) when the deploy
may go on. The rules, for both targets:

  * A deploy contains the revision that is live. A deploy that does not drops what the service is
    serving, which is how two people deploying from two branches undo each other.
    `--replace-baseline` is the deliberate exception: say so, and the owner approves it.

and for production (`prod`) besides:

  * The commit is on `main`. Production is not served from a feature branch or a curated copy of
    one; a change reaches it by reaching main first. `--hotfix` is the one way around: a commit
    that contains the live revision may go out first when production is broken, and then must be
    merged into main straight away (the note says so).
"""
from __future__ import annotations

import argparse
import subprocess
import sys

TARGETS = ("beta", "prod")


def git_ok(*args: str) -> bool:
    return subprocess.run(["git", *args], capture_output=True).returncode == 0


def problems(target: str, head: str, live: str, main: str, hotfix: bool = False,
             replace_baseline: bool = False, contains=None, exists=None) -> tuple[list[str], list[str]]:
    """(what stops the deploy, notes to print). `contains(a, b)`: a is an ancestor of b; `exists(rev)`."""
    contains = contains or (lambda ancestor, descendant: git_ok("merge-base", "--is-ancestor", ancestor, descendant))
    exists = exists or (lambda rev: git_ok("cat-file", "-e", f"{rev}^{{commit}}"))
    if target not in TARGETS:
        return [f"unknown target {target!r}"], []
    stop: list[str] = []
    notes: list[str] = []
    if replace_baseline:
        notes.append("replacing what is live on purpose (--replace-baseline)")
    elif not live:
        stop.append("the live revision is unknown (the service's /v1/source did not answer): "
                    "a deploy cannot tell what it would drop")
    elif not exists(live):
        stop.append(f"the live revision {live[:12]} is not in this clone: git fetch origin")
    elif not contains(live, head):
        stop.append(f"{head[:12]} does not contain the live revision {live[:12]}: it would drop what {target} serves. "
                    "Merge or rebase onto it (git merge " + live[:12] + "), or --replace-baseline on purpose")
    if target == "prod":
        if hotfix:
            if replace_baseline:
                stop.append("a hotfix must contain the live revision: --hotfix and --replace-baseline do not go together")
            notes.append("HOTFIX: not from main. Merge this commit into main straight after, or the next deploy drops it.")
        elif not (exists(main) and contains(head, main)):
            stop.append(f"{head[:12]} is not on {main}: production is deployed from main. "
                        "Merge it first; or --hotfix if production is broken and this must go out now")
    return stop, notes


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("check")
    check.add_argument("target")
    check.add_argument("--head", required=True)
    check.add_argument("--live", default="")
    check.add_argument("--main", default="origin/main")
    check.add_argument("--hotfix", action="store_true")
    check.add_argument("--replace-baseline", action="store_true")
    args = parser.parse_args(argv)
    stop, notes = problems(args.target, args.head, args.live, args.main, args.hotfix, args.replace_baseline)
    for line in stop:
        print(line)
    if not stop:
        for line in notes:
            print(line)
    return 1 if stop else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
