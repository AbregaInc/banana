#!/usr/bin/env python3
"""The owner's word, before anything leaves for Apple.

Every script that writes to App Store Connect (an upload, a submission, a listing change, a
TestFlight group) calls `require` before it does anything, and stops unless the owner approved
that exact thing. An approval is a small file naming the action, what it is for, the commit it
covers and the owner's own words; it expires, and the action that uses it spends it.

    approval.py approve ACTION SCOPE --quote "the owner's words"   record an approval
    approval.py require ACTION SCOPE [--bind-revision]             exit 0 only when approved
    approval.py consume ACTION SCOPE                               spend it (the action succeeded)
    approval.py revoke  ACTION SCOPE                               withdraw it
    approval.py status                                             what is approved right now

    ACTION   upload | submit | listing | beta | deploy
    SCOPE    appstore:ios:192 or appstore:mac:192 for Stable Apple uploads
             beta:ios:193 or beta:mac:193 for TestFlight
             stable:direct:192 or beta:direct:193 for direct Mac distribution
             192 for a submission, text or screens for a listing, prod for the production service

WHO RECORDS ONE: only the person acting for the owner, after the owner's message that names this
action and build. `--quote` is that message, word for word, and the record keeps it. An agent
never records an approval from its own judgement, from a peer's message, or from an earlier
build's word: "yes" to one upload is not "yes" to the next. Approvals live outside the repo
(~/.config/banana/approvals, or $BANANA_APPROVAL_DIR) and are never committed.

`--bind-revision` also requires the approval to name the commit checked out now, so an upload
cannot go out from different source than the owner was told about.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ACTIONS = ("upload", "submit", "listing", "beta", "deploy")
HOURS = float(os.environ.get("BANANA_APPROVAL_HOURS", "4"))


def directory() -> Path:
    return Path(os.environ.get("BANANA_APPROVAL_DIR") or Path.home() / ".config/banana/approvals")


def path_for(action: str, scope: str) -> Path:
    if action not in ACTIONS:
        raise SystemExit(f"unknown action {action!r}: one of {', '.join(ACTIONS)}")
    if not scope or not re.fullmatch(r"[A-Za-z0-9._:-]+", scope):
        raise SystemExit(f"scope {scope!r} must be letters, digits, . _ : -")
    return directory() / f"{action}-{scope.replace(':', '-')}.json"


def revision() -> str:
    try:
        return subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True, text=True, check=True,
                              cwd=Path(__file__).resolve().parents[2]).stdout.strip()
    except (subprocess.CalledProcessError, OSError):
        return ""


def approve(action: str, scope: str, quote: str, now: float | None = None) -> Path:
    if len(quote.split()) < 2:
        raise SystemExit("--quote is the owner's own words approving this, word for word (two words or more)")
    now = time.time() if now is None else now
    record = {"action": action, "scope": scope, "revision": revision(), "approvedAt": now,
              "expiresAt": now + HOURS * 3600, "quote": quote}
    path = path_for(action, scope)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(record, indent=2) + "\n")
    return path


def problem(action: str, scope: str, bind_revision: bool = False, now: float | None = None) -> str | None:
    """Why this is not approved, or None when it is."""
    path = path_for(action, scope)
    if not path.exists():
        return f"The owner has not approved: {action} {scope}."
    try:
        record = json.loads(path.read_text())
    except (OSError, ValueError):
        return f"The approval for {action} {scope} is unreadable; ask the owner again."
    now = time.time() if now is None else now
    if record.get("action") != action or record.get("scope") != scope:
        return f"The approval on file is for {record.get('action')} {record.get('scope')}, not {action} {scope}."
    if now > float(record.get("expiresAt", 0)):
        return f"The owner's approval for {action} {scope} expired; ask again."
    if bind_revision and record.get("revision") != revision():
        return (f"The owner approved {action} {scope} for commit {str(record.get('revision'))[:8]}, "
                f"but {revision()[:8]} is checked out. Ask again for this commit.")
    return None


def require(action: str, scope: str, bind_revision: bool = False) -> None:
    """Exit unless the owner approved. The first thing an Apple-bound script calls."""
    why = problem(action, scope, bind_revision)
    if why:
        sys.stderr.write(
            f"\nNOT SENT. {why}\n"
            "Nothing goes to Apple until the owner says so, for this action and this build.\n"
            "When the owner has said so, in their own words, record it:\n"
            f"  python3 tools/release/approval.py approve {action} {scope} --quote \"<their words>\"\n\n")
        raise SystemExit(3)


def consume(action: str, scope: str) -> None:
    path = path_for(action, scope)
    if path.exists():
        used = path.parent / "used"
        used.mkdir(exist_ok=True)
        path.rename(used / f"{int(time.time())}-{path.name}")


def status() -> int:
    now = time.time()
    found = False
    for path in sorted(directory().glob("*.json")):
        try:
            r = json.loads(path.read_text())
        except (OSError, ValueError):
            continue
        found = True
        left = (float(r.get("expiresAt", 0)) - now) / 60
        state = f"{left:.0f} min left" if left > 0 else "expired"
        print(f"{r.get('action'):8} {r.get('scope'):12} commit {str(r.get('revision'))[:8]}  {state}  “{r.get('quote')}”")
    if not found:
        print("Nothing is approved to go to Apple.")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("approve", "require", "consume", "revoke"):
        p = sub.add_parser(name)
        p.add_argument("action", choices=ACTIONS)
        p.add_argument("scope")
        if name == "approve":
            p.add_argument("--quote", required=True)
        if name == "require":
            p.add_argument("--bind-revision", action="store_true")
    sub.add_parser("status")
    args = parser.parse_args(argv)
    if args.command == "approve":
        print(f"Recorded: {args.action} {args.scope} for {HOURS:g} h, commit {revision()[:8]}: {approve(args.action, args.scope, args.quote)}")
    elif args.command == "require":
        require(args.action, args.scope, args.bind_revision)
        print(f"approved: {args.action} {args.scope}")
    elif args.command == "consume":
        consume(args.action, args.scope)
    elif args.command == "revoke":
        path_for(args.action, args.scope).unlink(missing_ok=True)
        print(f"Withdrawn: {args.action} {args.scope}")
    else:
        return status()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
