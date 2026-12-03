#!/usr/bin/env python3
"""What is live where, in one read-only command.

    python3 tools/release/status.py [--no-apple]

The two services (which commit each serves and how that sits against main), the recent deploys, the App
Store and TestFlight, the Mac direct feed tags, and anything the owner has approved to go to Apple. The
first thing to run before deploying, uploading or asking "is that out yet?". Nothing here writes.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HOSTS = {"beta": "https://beta-api.bananatheapp.com", "prod": "https://api.bananatheapp.com"}


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def git_ok(*args: str) -> bool:
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True).returncode == 0


def live_revision(host: str) -> str:
    try:
        # Cloudflare turns away urllib's default User-Agent.
        request = urllib.request.Request(host + "/v1/source", headers={"User-Agent": "banana-release-status"})
        with urllib.request.urlopen(request, timeout=15) as response:
            return json.load(response).get("revision", "")
    except (OSError, ValueError):
        return ""


def relation(live: str, main: str = "origin/main", exists=None, is_ancestor=None, count=None) -> str:
    """How a live commit sits against main, in words."""
    exists = exists or (lambda rev: git_ok("cat-file", "-e", f"{rev}^{{commit}}"))
    is_ancestor = is_ancestor or (lambda a, b: git_ok("merge-base", "--is-ancestor", a, b))
    count = count or (lambda a, b: int(git("rev-list", "--count", f"{a}..{b}") or 0))
    if not live:
        return "UNKNOWN: the service did not answer"
    if not exists(live):
        return "not in this clone: git fetch origin"
    if is_ancestor(live, main):
        behind = count(live, main)
        return "on main, up to date" if behind == 0 else f"on main, {behind} commit(s) behind"
    return f"NOT on main: a branch's commit (main is {count(live, main)} ahead of their common ground)"


def next_build_number(tag_names: list[str], apple_builds: list[int]) -> tuple[int, str]:
    """One past the highest build number seen anywhere (Mac release tags and App Store Connect), and where that was."""
    from_tags = [int(m.group(1)) for name in tag_names if (m := re.search(r"-(\d+)$", name))]
    highest = max([*from_tags, *apple_builds, 0])
    where = "a Mac tag" if from_tags and max(from_tags) >= max(apple_builds, default=0) else "App Store Connect"
    return highest + 1, where if highest else "nothing yet"


def _load_deploy_log():
    import importlib.util
    spec = importlib.util.spec_from_file_location("deploy_log", Path(__file__).resolve().with_name("deploy_log.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def latest_site_deploy(entries: list[dict] | None = None) -> dict | None:
    """Return the most recent successful LandingPage (`target == 'site'`) deploy entry."""
    if entries is None:
        log = _load_deploy_log()
        try:
            lines = log.path().read_text().splitlines()
        except OSError:
            return None
        entries = []
        for line in lines:
            try:
                entries.append(json.loads(line))
            except ValueError:
                continue
    for entry in reversed(entries):
        if entry.get("target") == "site" and entry.get("status") == "ok":
            return entry
    return None


def site() -> None:
    print("\nSITE")
    entry = latest_site_deploy()
    if not entry:
        print("  bananatheapp.com  (no deploy recorded yet via LandingPage/publish.sh)")
        return
    rev = entry.get("revision", "")
    subject = git("log", "-1", "--format=%s", rev)[:70] if rev and git_ok("cat-file", "-e", f"{rev}^{{commit}}") else ""
    at = entry.get("at", "")[:16].replace("T", " ")
    print(f"  bananatheapp.com  {rev[:8] or '?':8}  {relation(rev)} (deployed {at})")
    if subject:
        print(f"                    “{subject}”")


def services() -> None:
    print("SERVICES")
    for target, host in HOSTS.items():
        live = live_revision(host)
        subject = git("log", "-1", "--format=%s", live)[:70] if live and git_ok("cat-file", "-e", f"{live}^{{commit}}") else ""
        print(f"  {target:5} {live[:8] or '?':8}  {relation(live)}")
        if subject:
            print(f"        “{subject}”")
    print("  recent deploys:")
    print(subprocess.run([sys.executable, str(ROOT / "tools/release/deploy_log.py"), "recent", "4"], capture_output=True, text=True).stdout.rstrip())


def apple() -> list[int]:
    try:
        spec_path = ROOT / "tools/asc-builds.py"
        sys.dont_write_bytecode = True
        import importlib.util
        spec = importlib.util.spec_from_file_location("asc_builds_status", spec_path)
    except OSError:
        return []
    print("\nAPP STORE / TESTFLIGHT (read-only)")
    seen: list[int] = []
    try:
        import io, contextlib
        buffer = io.StringIO()
        module = importlib.util.module_from_spec(spec)
        with contextlib.redirect_stdout(buffer):
            spec.loader.exec_module(module)
        apps = module.get("/v1/apps", **{"filter[bundleId]": module.BUNDLE_ID, "fields[apps]": "name"})
        app = apps["data"][0]["id"]
        versions = module.get(f"/v1/apps/{app}/appStoreVersions", **{"limit": "12", "fields[appStoreVersions]": "versionString,platform,appStoreState,createdDate"})
        for d in sorted(versions["data"], key=lambda d: d["attributes"].get("createdDate") or "", reverse=True)[:4]:
            a = d["attributes"]
            print(f"  App Store {a['platform']:6} {a['versionString']:7} {a['appStoreState']}")
        builds = module.get("/v1/builds", **{"filter[app]": app, "sort": "-uploadedDate", "limit": "50", "include": "preReleaseVersion",
                                              "fields[builds]": "version,uploadedDate,processingState,preReleaseVersion",
                                              "fields[preReleaseVersions]": "version,platform"})
        pre = {i["id"]: i["attributes"] for i in builds.get("included", [])}
        seen = [int(d["attributes"]["version"]) for d in builds["data"] if str(d["attributes"].get("version", "")).isdigit()]
        for d in builds["data"][:4]:
            a = d["attributes"]; p = pre.get(((d.get("relationships") or {}).get("preReleaseVersion", {}).get("data") or {}).get("id"), {})
            print(f"  TestFlight {p.get('platform', '?'):6} {p.get('version', '?'):7} build {a['version']:5} {str(a.get('uploadedDate'))[:10]}  {a.get('processingState')}")
    except (SystemExit, KeyError, IndexError, OSError, TypeError) as error:
        print(f"  (not available here: {str(error)[:90] or type(error).__name__})")
    return seen


def tags() -> None:
    print("\nMAC DIRECT FEEDS (latest tag of each kind)")
    for pattern in ("mac-beta-v*", "mac-v*"):
        latest = git("tag", "--list", pattern, "--sort=-creatordate").splitlines()
        print(f"  {pattern:12} {latest[0] if latest else '-'}")


def approvals() -> None:
    print("\nAPPROVED TO GO TO APPLE / PRODUCTION (tools/release/approval.py)")
    print(subprocess.run([sys.executable, str(ROOT / "tools/release/approval.py"), "status"], capture_output=True, text=True).stdout.rstrip())


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--no-apple", action="store_true", help="skip App Store Connect")
    args = parser.parse_args(argv)
    git("fetch", "-q", "origin")
    print(f"main is {git('rev-parse', '--short', 'origin/main')}; this checkout is {git('rev-parse', '--short', 'HEAD')} on {git('rev-parse', '--abbrev-ref', 'HEAD')}\n")
    services()
    site()
    built = [] if args.no_apple else apple()
    tags()
    number, where = next_build_number(git("tag", "--list", "mac-v*", "mac-beta-v*").splitlines(), built)
    print(f"\nNEXT BUILD NUMBER  {number}   (one past the highest seen: {where}; use it for every channel)")
    approvals()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
