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
    where = "App Store Connect"
    if from_tags and max(from_tags) == highest:
        where = "an App Store tag" if any(t.startswith("appstore-v") and t.endswith(f"-{highest}") for t in tag_names) else "a Mac tag"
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


def _load_asc():
    import importlib.util
    spec = importlib.util.spec_from_file_location("asc_builds_status", ROOT / "tools/asc-builds.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def store_versions(asc, app: str) -> None:
    versions = asc.fetch(f"/v1/apps/{app}/appStoreVersions", **{
        "limit": "12", "fields[appStoreVersions]": "versionString,platform,appStoreState,createdDate"})
    recent = sorted((d["attributes"] for d in versions["data"]), key=lambda a: a.get("createdDate") or "", reverse=True)
    for version in recent[:4]:
        print(f"  App Store {version['platform']:6} {version['versionString']:7} {version['appStoreState']}")


APPROVED = {"READY_FOR_SALE", "PENDING_DEVELOPER_RELEASE", "PENDING_APPLE_RELEASE", "PROCESSING_FOR_APP_STORE",
            "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE"}


def version_key(version: str) -> tuple[int, ...]:
    parts = [int(part) for part in version.split(".")]
    return tuple(parts + [0] * (3 - len(parts)))


def closed_by(versions: list[dict], platform: str, version: str) -> str | None:
    approved = [v["versionString"] for v in versions if v["platform"] == platform and v["appStoreState"] in APPROVED]
    highest = max(approved, key=version_key, default=None)
    return highest if highest and version_key(version) <= version_key(highest) else None


def require_open(platform: str, version: str) -> int:
    name = {"ios": "IOS", "mac": "MAC_OS"}[platform]
    try:
        asc = _load_asc()
        found = asc.fetch(f"/v1/apps/{asc.app_for_bundle()}/appStoreVersions", **{
            "limit": "50", "filter[platform]": name, "fields[appStoreVersions]": "versionString,platform,appStoreState"})
        closed = closed_by([d["attributes"] for d in found["data"]], name, version)
    except (ImportError, SystemExit, KeyError, ValueError, OSError, TypeError) as error:
        print(f"could not ask Apple whether {platform} {version} is open: {error}")
        return 0
    if closed:
        print(f"Apple takes no more {platform} builds of {version}: {closed} is approved. Use a higher --version.")
        return 1
    print(f"{platform} {version} is open for builds")
    return 0


def apple() -> list[int]:
    print("\nAPP STORE / TESTFLIGHT (read-only)")
    seen: list[int] = []
    try:
        asc = _load_asc()
    except (ImportError, OSError, SystemExit) as error:
        print(f"  Apple build numbers unavailable: {error}")
        return seen
    try:
        app = asc.app_for_bundle()
        builds = asc.app_builds(app)
        seen.extend(asc.build_numbers(builds))
        asc.show_builds("Primary", builds, 4)
        store_versions(asc, app)
    except (ImportError, SystemExit, KeyError, ValueError, OSError, TypeError) as error:
        print(f"  Primary unavailable: {error}. The build inventory may be incomplete.")
    return seen


def tags() -> None:
    print("\nRELEASE TAGS (latest of each kind)")
    for pattern in ("mac-beta-v*", "mac-v*", "appstore-v*"):
        latest = git("tag", "--list", pattern, "--sort=-creatordate").splitlines()
        print(f"  {pattern:12} {latest[0] if latest else '-'}")


def approvals() -> None:
    print("\nAPPROVED TO GO TO APPLE / PRODUCTION (tools/release/approval.py)")
    print(subprocess.run([sys.executable, str(ROOT / "tools/release/approval.py"), "status"], capture_output=True, text=True).stdout.rstrip())


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--no-apple", action="store_true", help="skip App Store Connect")
    parser.add_argument("--require-open", nargs=2, metavar=("PLATFORM", "VERSION"),
                        help="exit 1 when Apple no longer takes builds of this version for ios or mac")
    args = parser.parse_args(argv)
    if args.require_open:
        return require_open(*args.require_open)
    git("fetch", "-q", "origin")
    print(f"main is {git('rev-parse', '--short', 'origin/main')}; this checkout is {git('rev-parse', '--short', 'HEAD')} on {git('rev-parse', '--abbrev-ref', 'HEAD')}\n")
    services()
    site()
    built = [] if args.no_apple else apple()
    tags()
    number, where = next_build_number(git("tag", "--list", "mac-v*", "mac-beta-v*", "appstore-v*").splitlines(), built)
    print(f"\nNEXT BUILD NUMBER  {number}   (one past the highest seen: {where}; use it for every channel)")
    approvals()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
