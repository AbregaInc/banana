import argparse
import datetime
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

GIB = 1024 ** 3
HOUR = 3600
CACHE_LIMIT_GIB = float(os.environ.get("BANANA_CACHE_LIMIT_GB", "15"))
BUILD_NAMES = {"sim", "mac-check", "ios-beta", "ios-owner", "physical-stress-dd"}
OUTPUTS = {"Build", "Index.noindex", "CompilationCache.noindex", "ModuleCache.noindex",
           "SDKStatCaches.noindex", "SDKExplicitPrecompiledModules"}
PROTECTED = {".keep-build", ".git", ".agent-owner"}
SUFFIXES = (".xcarchive", ".dSYM", ".xcresult", ".safetensors", ".gguf", ".raw", ".img", ".ipa")


def git(root, *args):
    return subprocess.check_output(["git", "-C", root, *args], text=True).strip()


def free_gib(root):
    return shutil.disk_usage(root).free / GIB


def tier(free):
    if free < 20:
        return "critical"
    if free < 50:
        return "urgent"
    if free < 100:
        return "low"
    return "routine" if free < 150 else "healthy"


def clears_cache(size, free):
    return size >= CACHE_LIMIT_GIB or tier(free) == "critical"


def safe_dir(path):
    return path.is_dir() and path.resolve() == path and path.stat().st_uid == os.getuid()


def children(path):
    return list(path.iterdir()) if safe_dir(path) else []


def protected(path):
    return any((path / name).exists() for name in PROTECTED)


def fail(error):
    raise error


def eligible(path, cutoff):
    if not safe_dir(path) or path.stat().st_mtime > cutoff:
        return False
    for parent, dirs, files in os.walk(path, onerror=fail):
        for name in dirs + files:
            item = Path(parent) / name
            if name in PROTECTED or name.endswith(SUFFIXES) or item.lstat().st_mtime > cutoff:
                return False
            if not item.is_symlink() and item.is_dir() and os.path.ismount(item):
                return False
    return True


def candidates(root, free):
    build = root / ".build"
    if not protected(build):
        for folder in children(build):
            if folder.name in BUILD_NAMES and safe_dir(folder) and not protected(folder):
                for output in OUTPUTS:
                    yield folder / output, 6 if free < 100 else 24
        yield build / "test-scratch", 48
    for study in children(root / "private/research"):
        marker = study / ".finalized"
        if safe_dir(study) and not protected(study) and marker.is_file() and not marker.is_symlink():
            if time.time() - marker.stat().st_mtime >= 168 * HOUR:
                for name in ("scratch", "builds"):
                    yield study / name, 168


def backups(folder):
    groups = {}
    for path in children(folder):
        match = re.fullmatch(r"(Banana(?: Beta)?)-[0-9]+-[0-9]{8}-[0-9]{6}\.app", path.name)
        if match and safe_dir(path):
            groups.setdefault(match[1], []).append(path)
    for group in groups.values():
        yield from sorted(group, key=lambda p: p.name[-19:], reverse=True)[2:]


def worktrees(root):
    rows = git(root, "worktree", "list", "--porcelain", "-z").split("\0\0")
    for row in rows:
        fields = dict(field.partition(" ")[::2] for field in row.split("\0"))
        if "bare" in fields or "worktree" not in fields:
            continue
        path = Path(fields["worktree"])
        if path.is_dir() and path.resolve() == path:
            yield path, fields


def report(root, fields, busy, seen, main):
    head = fields.get("HEAD", "")
    labels = []
    if busy:
        labels.append("active or reserved")
    if head in seen:
        labels.append("same commit as " + seen[head])
    seen[head] = str(root)
    if main and head and subprocess.run(["git", "-C", root, "merge-base", "--is-ancestor", head, main]).returncode == 0:
        labels.append("merged")
    metadata = Path(git(root, "rev-parse", "--absolute-git-dir"))
    task = metadata / "banana-task"
    owner = task.read_text().strip() if task.is_file() and not task.is_symlink() else fields.get("branch", "unclaimed")
    last = max(p.stat().st_mtime for p in (root, metadata / "HEAD", metadata / "index") if p.exists())
    if not busy and time.time() - last > 7 * 86400:
        labels.append("possibly stale")
    print("review", root, owner, ", ".join(labels))


def remove(path, hours, dry, active, root=None):
    if not safe_dir(path) or any(path == p or path in p.parents for p in active):
        return
    if not eligible(path, time.time() - hours * HOUR):
        return
    if root and git(root, "ls-files", "--", str(path.relative_to(root))):
        return
    print("would remove" if dry else "removing", path, flush=True)
    if not dry:
        shutil.rmtree(path)


def sweep(root, dry, preflight):
    before = free_gib(root)
    print(datetime.datetime.now().isoformat(timespec="seconds"), tier(before), round(before, 1), "GiB free")
    processes = subprocess.check_output(["ps", "-axww", "-o", "comm="], text=True).splitlines()
    if any(Path(p).name in {"xcodebuild", "swift-build", "swift-frontend", "xctrace"} for p in processes):
        print("busy, skipping cleanup")
        return False
    opened = subprocess.run(["/usr/sbin/lsof", "-nP", "-d", "cwd", "-Fn"], capture_output=True, text=True, timeout=30)
    if opened.returncode or not opened.stdout:
        raise RuntimeError("cannot check active processes")
    active = {Path(line[1:]) for line in opened.stdout.splitlines() if line.startswith("n/")}
    active.update(Path(p) for p in processes if p.startswith("/"))
    caches = Path.home() / "Library/Caches"
    cache = caches / "banana-xcode-cas"
    if safe_dir(cache):
        size = int(subprocess.check_output(["du", "-sk", cache]).split()[0]) / 1048576
        if clears_cache(size, before):
            remove(cache, 0, dry, active)
    for path in backups(caches / "banana-app-backups"):
        remove(path, 0, dry, active)
    seen = {}
    main = git(root, "branch", "-r", "--list", "origin/main")
    for tree, fields in worktrees(root):
        busy = ("locked" in fields or (tree / ".agent-owner").exists() or (tree / ".keep-build").exists()
                or any(tree == p or tree in p.parents for p in active))
        if not preflight:
            report(tree, fields, busy, seen, main)
        if busy:
            continue
        for path, hours in candidates(tree, before):
            remove(path, hours, dry, active, tree)
    after = free_gib(root)
    print(f"free space change {after-before:+.2f} GiB, {after:.2f} GiB available")
    return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument("--claim")
    parser.add_argument("--pressure", action="store_true")
    args = parser.parse_args()
    root = args.root.resolve()
    if args.claim is not None:
        metadata = Path(git(root, "rev-parse", "--absolute-git-dir"))
        task = metadata / "banana-task"
        if task.is_symlink() or not args.claim.strip():
            parser.error("supply a task description")
        task.write_text(" ".join(args.claim.split()) + "\n")
        return
    if args.pressure and not args.dry_run:
        log = Path.home() / "Library/Logs/Banana/storage.log"
        if log.is_file() and not log.is_symlink() and log.stat().st_size > 2 * 1024 * 1024:
            log.write_bytes(log.read_bytes()[-512 * 1024:])
        receipt = log.parent / "last-sweep"
        now = datetime.datetime.now()
        due = now.replace(hour=3, minute=15, second=0, microsecond=0)
        if now < due:
            due -= datetime.timedelta(days=1)
        args.pressure = receipt.exists() and receipt.stat().st_mtime >= due.timestamp()
        if args.pressure and free_gib(root) >= 100:
            return
    else:
        receipt = None
    if args.preflight and free_gib(root) >= 50:
        return
    try:
        completed = sweep(root, args.dry_run, args.preflight or args.pressure)
        if completed and receipt and not args.pressure and not args.dry_run:
            receipt.touch()
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        if not args.preflight:
            raise
        print("Cleanup deferred", error, file=sys.stderr)
    finally:
        free = free_gib(root)
        if free < 100 and not args.dry_run:
            message = f"Banana storage {tier(free)}. {free:.1f} GiB free. Review the storage log."
            print(message, file=sys.stderr)
            stamp = Path.home() / "Library/Logs/Banana" / ("alert-" + tier(free))
            if not stamp.exists() or time.time() - stamp.stat().st_mtime > 12 * HOUR:
                stamp.parent.mkdir(parents=True, exist_ok=True)
                subprocess.run(["/usr/bin/osascript", "-e", f'display notification "{message}" with title "Banana"'])
                stamp.touch()
        if args.preflight and free < 20:
            sys.exit("Build blocked below 20 GiB free. Clear space and retry.")


if __name__ == "__main__":
    main()
