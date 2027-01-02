#!/usr/bin/env python3
"""Capture and compose Banana's complete App Store submission package."""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import plistlib
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path
from zoneinfo import ZoneInfo

from PIL import Image


ROOT = Path(__file__).resolve().parents[2]
TOOL = Path(__file__).resolve().parent
MANIFEST = TOOL / "manifest.json"
FLAVOURS = TOOL / "flavours"
DERIVED = ROOT / ".build/sim"
MAC_DERIVED = ROOT / ".build/mac-check"
JOBS = os.environ.get("BUILD_JOBS") or str(os.cpu_count() or 4)


def xcodebuild(derived: Path) -> list[str]:
    return [str(ROOT / "tools/agents/xcode-lock.sh"), "-l", "build", "-d", str(derived), "xcodebuild"]
def _bundle_id() -> str:
    """The bundle id the simulator build was made with: yours (Config/Local.xcconfig), else the stand-in."""
    import re
    for name in ("Local.xcconfig", "Base.xcconfig"):
        path = ROOT / "Config" / name
        if path.exists():
            found = re.search(r"^BANANA_BUNDLE_ID\s*=\s*(\S+)", path.read_text(), re.M)
            if found:
                return found.group(1)
    raise SystemExit("BANANA_BUNDLE_ID is not set in Config/")


BUNDLE_ID = _bundle_id()
STORE_CAPTURE = "--store-capture"
WATCH_BUNDLE_ID = BUNDLE_ID + ".watchkitapp"
MAC_APP = "Banana Beta.app"


def run(command: list[str], *, check: bool = True, capture: bool = False, environment: dict[str, str] | None = None) -> str:
    print("+", " ".join(command))
    result = subprocess.run(
        command,
        cwd=ROOT,
        env={**os.environ, **(environment or {})},
        check=False,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )
    if check and result.returncode:
        if result.stdout:
            print(result.stdout)
        raise RuntimeError(f"Command failed ({result.returncode}): {' '.join(command)}")
    return result.stdout or ""


def binary_hash(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def product_code(executable: Path) -> Path:
    debug_library = executable.with_name(executable.name + ".debug.dylib")
    return debug_library if debug_library.is_file() else executable


def record_captures(output: Path, platform: str, executable: Path, before: str) -> None:
    if binary_hash(executable) != before:
        raise RuntimeError("The app executable changed during capture; keep the raw images for inspection.")
    path = output / "capture-status.json"
    status = json.loads(path.read_text()) if path.exists() else {"freshPlatforms": {}}
    status.setdefault("freshPlatforms", {})[platform] = {
        "capturedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "binarySHA256": before,
        "sourceNote": "Actual product hash. A provided product need not match the current checkout.",
        "rawSHA256": {p.name: binary_hash(p) for p in sorted((output / "raw" / platform).glob("*.png"))},
    }
    status["submissionReady"] = False
    status["rawCaptureStatus"] = "Fresh captures recorded for: " + ", ".join(sorted(status["freshPlatforms"]))
    status["rawSHA256"] = {str(p.relative_to(output)): binary_hash(p) for p in sorted((output / "raw").rglob("*.png"))}
    path.write_text(json.dumps(status, indent=2) + "\n")


def available_device(name: str) -> str:
    payload = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "-j"], capture=True))
    candidates = [
        device
        for runtime in payload["devices"].values()
        for device in runtime
        if device["name"] == name and device.get("isAvailable", True)
    ]
    if not candidates:
        raise RuntimeError(f"Required simulator is unavailable: {name}")
    return candidates[-1]["udid"]


def boot(udid: str) -> None:
    run(["xcrun", "simctl", "boot", udid], check=False)
    run(["xcrun", "simctl", "bootstatus", udid, "-b"])


def status_bar_time(clock: dict[str, str] | None, now: datetime.datetime | None = None) -> str:
    if clock is None:
        return "9:41"
    zone = ZoneInfo(clock["TZ"]) if clock else None
    day = (now or datetime.datetime.now(datetime.timezone.utc)).astimezone(zone).date()
    return datetime.datetime.combine(day, datetime.time(9, 41)).astimezone().isoformat(timespec="milliseconds")


def deterministic_status_bar(udid: str, clock: dict[str, str] | None = None) -> None:
    override = ["xcrun", "simctl", "status_bar", udid, "override"]
    run([*override, "--batteryState", "charged", "--batteryLevel", "100", "--wifiBars", "3", "--cellularBars", "4"])
    run([*override, "--time", status_bar_time(clock)])


def write_demo_audio(data_container: Path) -> None:
    documents = data_container / "Documents"
    documents.mkdir(parents=True, exist_ok=True)
    destination = documents / "banana-demo.wav"
    rate = 8_000
    duration = 2
    with wave.open(str(destination), "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(rate)
        audio.writeframes(struct.pack("<h", 0) * rate * duration)


def load_manifest(flavour: str | None) -> dict:
    """The manifest, with a flavour's scenes in place of the full app's and its settings under
    "flavour". A flavour names only the platforms it has a set for (no Watch for an app with none)."""
    manifest = json.loads(MANIFEST.read_text())
    manifest["flavour"] = {"name": "full"}
    if not flavour:
        return manifest
    path = FLAVOURS / f"{flavour}.json"
    if not path.exists():
        raise SystemExit(f"No flavour {flavour}: {path} is missing")
    spec = json.loads(path.read_text())
    for key in [k for k in manifest if k.endswith("_scenes")]:
        del manifest[key]
    for key, value in spec.items():
        if key.endswith("_scenes"):
            manifest[key] = value
    manifest["capture"].update(spec.get("capture", {}))
    manifest["flavour"] = {k: v for k, v in spec.items() if not k.endswith("_scenes") and k != "capture"}
    manifest["flavour"]["name"] = flavour
    return manifest


def flavour_build_settings(manifest: dict) -> list[str]:
    """The flavour's xcconfig, which gives the app its module set (flavours/<name>.xcconfig)."""
    xcconfig = manifest["flavour"].get("xcconfig")
    return ["-xcconfig", str(ROOT / xcconfig)] if xcconfig else []


def base_setting(name: str) -> str:
    for line in (ROOT / "Config/Base.xcconfig").read_text().splitlines():
        found = re.match(rf"^{re.escape(name)}\s*=(.*)$", line)
        if found:
            return found.group(1).strip()
    raise SystemExit(f"{name} is not in Config/Base.xcconfig")


def check_modules(manifest: dict, info_plist: Path) -> None:
    """A flavour's capture must come from a build with exactly its modules, never a leftover
    build of the full app: its screens would show what the listed app doesn't have."""
    setting = manifest["flavour"].get("modules_setting")
    modules = manifest["flavour"].get("modules")
    if setting is None and modules is None:
        return
    expected = set(base_setting(setting).split() if setting else modules)
    with info_plist.open("rb") as handle:
        carried = set(str(plistlib.load(handle).get("BananaModules", "")).split())
    if carried != expected:
        raise RuntimeError(
            f"{info_plist.parent}: the build carries {sorted(carried) or 'no modules'}, the "
            f"{manifest['flavour']['name']} set needs {sorted(expected) or 'no modules'}. "
            "Build it with the flavour (drop --skip-build / --ios-app / --mac-app)."
        )


def build_iphone(udid: str, manifest: dict) -> Path:
    run(
        [
            *xcodebuild(DERIVED), "-project", "Banana.xcodeproj", "-scheme", "Banana",
            "-configuration", "Debug", "-destination", f"id={udid}",
            "-derivedDataPath", str(DERIVED), *flavour_build_settings(manifest), "-jobs", JOBS, "build",
        ]
    )
    return DERIVED / "Build/Products/Debug-iphonesimulator/Banana.app"


def build_watch(udid: str) -> Path:
    run(
        [
            *xcodebuild(DERIVED), "-project", "Banana.xcodeproj", "-scheme", "BananaWatch",
            "-configuration", "Debug", "-destination", f"id={udid}",
            "-derivedDataPath", str(DERIVED), "-jobs", JOBS, "build",
        ]
    )
    return DERIVED / "Build/Products/Debug-watchsimulator/BananaWatch.app"


def build_mac(manifest: dict) -> Path:
    """The Beta variant, signed. It has its own bundle id and keeps everything it writes in its
    own folder (`AppSupport.directory`), so a capture can never read or change the data of the
    Banana installed on this Mac. This used to build the daily app's own target unsigned, which
    shares that app's identity and its files in ~/Library/Application Support.

    Signing may need the developer portal: pass the App Store Connect key through AUTH_ARGS, as
    for tools/mac-install.sh.
    """
    run(
        [
            *xcodebuild(MAC_DERIVED), "-project", "Banana.xcodeproj", "-scheme", "BananaMacBeta",
            "-configuration", "Debug", "ONLY_ACTIVE_ARCH=YES",
            "-derivedDataPath", str(MAC_DERIVED), "-allowProvisioningUpdates",
            *shlex.split(os.environ.get("AUTH_ARGS", "")), *flavour_build_settings(manifest),
            "-jobs", JOBS, "build",
        ]
    )
    return MAC_DERIVED / "Build/Products/Debug" / MAC_APP


def mac_executable(app: Path) -> Path:
    return app / "Contents/MacOS" / app.stem


def mac_process_id(app: Path) -> int:
    executable = mac_executable(app)
    command_prefix = f"{executable} "
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        processes = run(["ps", "-axo", "pid=,command="], capture=True)
        matches = []
        for line in processes.splitlines():
            fields = line.strip().split(maxsplit=1)
            if len(fields) != 2:
                continue
            pid, command = fields
            if command.startswith(command_prefix) and "--ui-audit" in command:
                matches.append(int(pid))
        if matches:
            return max(matches)
        time.sleep(0.25)
    raise RuntimeError(f"Mac capture timed out waiting for {executable}")


def mac_window_id(pid: int, app: Path | None = None) -> str:
    finder = DERIVED / "window_id"
    source = TOOL / "window_id.swift"
    if not finder.exists() or finder.stat().st_mtime < source.stat().st_mtime:
        finder.parent.mkdir(parents=True, exist_ok=True)
        run(["xcrun", "swiftc", str(source), "-o", str(finder)])

    started = time.monotonic()
    deadline = started + 60
    asked_again = False
    while time.monotonic() < deadline:
        identifier = run([str(finder), str(pid)], check=False, capture=True).strip()
        if identifier.isdigit():
            return identifier
        if app is not None and not asked_again and time.monotonic() - started > 8:
            asked_again = True
            run(["open", str(app)], check=False)
        time.sleep(0.25)
    raise RuntimeError("Mac capture timed out waiting for the Banana window")


def capture_mac_window(pid: int, identifier: str, destination: Path) -> None:
    """The window, and any window of the app lying over it (a sheet is a window of its own, so
    `screencapture -l` of the window alone left the forecast sheet out), pasted at its place."""
    run(["screencapture", "-x", "-o", "-l", identifier, str(destination)])
    listing = run([str(DERIVED / "window_id"), str(pid), "--all"], check=False, capture=True)
    windows = [line.split() for line in listing.splitlines() if len(line.split()) == 5]
    main = next((w for w in windows if w[0] == identifier), None)
    if main is None:
        return
    mx, my, mw, mh = map(float, main[1:])
    base = Image.open(destination).convert("RGBA")
    scale = base.width / mw
    for window in windows:
        x, y, w, h = map(float, window[1:])
        inside = window[0] != identifier and x >= mx - 1 and y >= my - 1 and x + w <= mx + mw + 1 and y + h <= my + mh + 1
        if not inside:
            continue
        over = destination.with_name(destination.stem + f"-window-{window[0]}.png")
        run(["screencapture", "-x", "-o", "-l", window[0], str(over)])
        with Image.open(over) as layer:
            sheet = layer.convert("RGBA").resize((round(w * scale), round(h * scale)), Image.Resampling.LANCZOS)
        base.alpha_composite(sheet, (round((x - mx) * scale), round((y - my) * scale)))
        over.unlink()
    base.save(destination, "PNG")


def stop_mac_app(app: Path) -> None:
    executable = mac_executable(app)
    pattern = rf"^{re.escape(str(executable))}( |$)"
    run(["pkill", "-TERM", "-f", pattern], check=False)
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if not run(["pgrep", "-f", pattern], check=False, capture=True).strip():
            return
        time.sleep(0.1)
    run(["pkill", "-KILL", "-f", pattern], check=False)


MORNING_ZONES = ("America/New_York", "America/Los_Angeles", "Pacific/Honolulu", "Pacific/Auckland", "Australia/Sydney", "Asia/Tokyo",
                 "Asia/Singapore", "Asia/Dhaka", "Asia/Dubai", "Europe/Athens", "Europe/Paris", "Europe/London",
                 "America/Sao_Paulo")


def morning_zone(now: datetime.datetime) -> str:
    def distance(name: str) -> float:
        local = now.astimezone(ZoneInfo(name))
        hours = abs(local.hour + local.minute / 60 - 10)
        return min(hours, 24 - hours)

    return min(MORNING_ZONES, key=distance)


def scene_clock(scene: dict) -> dict[str, str]:
    if "--assistant-canned" in scene["route"]:
        return {}
    return {"TZ": morning_zone(datetime.datetime.now(datetime.timezone.utc))}


def at_home(clock: dict[str, str]) -> list[str]:
    return ["-tripTimeZoneHome", clock["TZ"]] if clock else []


def settled_screenshot(udid: str, destination: Path, settle: float) -> None:
    """Screenshot after first render, not before it, and only once two in a row are the same.

    A cold launch right after a fresh install can take longer than the settle window to put
    its first frame up; the capture then lands on the empty window background and every scene
    in the run ships blank. A near-uniform frame is never a real scene, so treat it as
    "not rendered yet", wait, and recapture — and fail loudly rather than emit a blank.
    """
    from PIL import Image, ImageChops, ImageStat

    previous = None
    for attempt in range(12):
        time.sleep(settle if attempt == 0 else 2)
        run(["xcrun", "simctl", "io", udid, "screenshot", "--type=png", str(destination)])
        with Image.open(destination) as shot:
            pixels = shot.convert("RGB")
        if ImageStat.Stat(pixels.convert("L")).stddev[0] < 15:
            print("  blank frame, waiting for first render…")
            continue
        if previous is not None and ImageChops.difference(pixels, previous).getbbox() is None:
            return
        previous = pixels
    raise RuntimeError(f"Capture stayed blank or kept moving: {destination}")


def forget_retired_scenes(scenes: list[dict], *folders: Path) -> None:
    """A scene the manifest no longer names leaves no image behind: the landing copy and the
    upload take whatever is in the folder (`--keep-output` runs kept them)."""
    named = {f"{scene['id']}.png" for scene in scenes}
    for folder in folders:
        for stale in folder.glob("*.png"):
            if stale.name not in named:
                stale.unlink()


def capture_ios(manifest: dict, output: Path, skip_build: bool, ios_app: Path | None,
                platform: str, folder: str, udid: str | None = None) -> None:
    """The iPhone set or the iPad set: the same app, another simulator and another canvas."""
    udid = udid or available_device(manifest["capture"][f"{platform}_device"])
    boot(udid)
    deterministic_status_bar(udid)
    if platform == "ipad":
        emulator = [os.environ.get("ORCA_CLI_COMMAND", "orca"), "emulator"]
        target = ["--device", udid, "--worktree", "path:" + str(ROOT), "--json"]
        run([*emulator, "attach", *target])
        run([*emulator, "rotate", manifest["capture"]["ipad_orientation"], *target])
    run(["xcrun", "simctl", "ui", udid, "appearance", "light"], check=False)
    run(["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.keyboard.preferences",
         "DidShowContinuousPathIntroduction", "-bool", "true"], check=False)
    if ios_app is not None:
        app = ios_app
    elif skip_build:
        app = DERIVED / "Build/Products/Debug-iphonesimulator/Banana.app"
    else:
        app = build_iphone(udid, manifest)
    if not app.exists():
        raise RuntimeError(f"Missing iOS simulator build: {app}")
    check_modules(manifest, app / "Info.plist")
    executable = product_code(app / "Banana")
    captured_binary = binary_hash(executable)
    run(["xcrun", "simctl", "uninstall", udid, BUNDLE_ID], check=False)
    run(["xcrun", "simctl", "install", udid, str(app)])
    run(["xcrun", "simctl", "privacy", udid, "grant", "contacts", BUNDLE_ID], check=False)
    data_path = Path(run(["xcrun", "simctl", "get_app_container", udid, BUNDLE_ID, "data"], capture=True).strip())
    write_demo_audio(data_path)
    run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE_ID,
         "--ui-audit", "--disable-icloud", "--ui-preview", STORE_CAPTURE])
    time.sleep(10)
    run(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], check=False)

    expected = tuple(manifest["capture"][f"{platform}_size"])
    raw_dir = output / f"raw/{platform}"
    final_dir = output / f"screenshots/{folder}"
    raw_dir.mkdir(parents=True, exist_ok=True)
    final_dir.mkdir(parents=True, exist_ok=True)
    forget_retired_scenes(manifest[f"{platform}_scenes"], raw_dir, final_dir)
    for scene in manifest[f"{platform}_scenes"]:
        raw = raw_dir / f"{scene['id']}.png"
        final = final_dir / f"{scene['id']}.png"
        clock = scene_clock(scene)
        deterministic_status_bar(udid, clock)
        run(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], check=False)
        run(
            [
                "xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE_ID,
                "--ui-audit", "--disable-icloud", STORE_CAPTURE,
                "-finishSetupDismissed", "YES", "-planNotificationsLater", "YES",
                "-planRemindersLater", "YES", "-planBusyCalendarsLater", "YES", *at_home(clock), *scene["route"],
            ],
            environment={f"SIMCTL_CHILD_{key}": value for key, value in clock.items()},
        )
        settled_screenshot(udid, raw, scene.get("settle_seconds", manifest["capture"]["settle_seconds"]))
        with Image.open(raw) as image:
            if platform == "ipad" and image.size != expected:
                raise RuntimeError(
                    f"{raw}: the iPad simulator gave {image.width}x{image.height}, not "
                    f"{expected[0]}x{expected[1]}. Check the emulator orientation before retrying."
                )
        run(
            [
                sys.executable, str(TOOL / "compose.py"), "--platform", platform,
                "--manifest", str(output / "manifest.json"),
                "--raw", str(raw), "--output", str(final), "--scene", scene["id"],
            ]
        )

    record_captures(output, platform, executable, captured_binary)


def capture_iphone(manifest: dict, output: Path, skip_build: bool, ios_app: Path | None = None,
                   udid: str | None = None) -> None:
    capture_ios(manifest, output, skip_build, ios_app, "iphone", "iphone-6.9", udid)


def capture_ipad(manifest: dict, output: Path, skip_build: bool, ios_app: Path | None = None,
                 udid: str | None = None) -> None:
    capture_ios(manifest, output, skip_build, ios_app, "ipad", "ipad-13", udid)


def capture_watch(manifest: dict, output: Path, skip_build: bool) -> None:
    udid = available_device(manifest["capture"]["watch_device"])
    boot(udid)
    deterministic_status_bar(udid)
    app = DERIVED / "Build/Products/Debug-watchsimulator/BananaWatch.app" if skip_build else build_watch(udid)
    if not app.exists():
        raise RuntimeError(f"Missing Watch build: {app}")
    executable = app / "BananaWatch"
    captured_binary = binary_hash(executable)
    run(["xcrun", "simctl", "uninstall", udid, WATCH_BUNDLE_ID], check=False)
    run(["xcrun", "simctl", "install", udid, str(app)])
    raw_dir = output / "raw/watch"
    final_dir = output / "screenshots/watch"
    raw_dir.mkdir(parents=True, exist_ok=True)
    final_dir.mkdir(parents=True, exist_ok=True)
    for scene in manifest["watch_scenes"]:
        destination = raw_dir / f"{scene['id']}.png"
        run(["xcrun", "simctl", "terminate", udid, WATCH_BUNDLE_ID], check=False)
        run(
            [
                "xcrun", "simctl", "launch", "--terminate-running-process", udid,
                WATCH_BUNDLE_ID, *scene["route"],
            ]
        )
        settled_screenshot(udid, destination, manifest["capture"]["settle_seconds"])
        with Image.open(destination) as capture:
            flattened = Image.new("RGBA", capture.size, (0, 0, 0, 255))
            flattened.alpha_composite(capture.convert("RGBA"))
            flattened.convert("RGB").save(final_dir / destination.name, "PNG", optimize=True)

    record_captures(output, "watch", executable, captured_binary)


def capture_mac_offscreen(manifest: dict, output: Path, app: Path) -> None:
    executable = mac_executable(app)
    product = product_code(executable)
    captured_binary = binary_hash(product)
    with tempfile.TemporaryDirectory(prefix="banana-store-mac-") as folder:
        work = Path(folder)
        script = work / "capture.txt"
        for scene in manifest["mac_scenes"]:
            scene_id = scene["id"]
            destination = work / scene_id
            settle = scene.get("settle_seconds", manifest["capture"]["settle_seconds"])
            width, height = scene.get("window", manifest["capture"]["mac_window"]).split("x")
            clock = scene_clock(scene)
            script.write_text(f"size {width} {height}\nwait {settle}\nshot store\n")
            run([
                str(executable), "--ui-audit", "--ui-preview", "--disable-icloud", "--no-space-sync", STORE_CAPTURE,
                "--mail-key-never-ordered", "--mail-key-script", str(script), "--mail-key-out", str(destination),
                "--appearance", manifest["capture"]["mac_appearance"], "--mac-section", scene["section"],
                "--modules", manifest["capture"]["mac_modules"], "-onboardingCompleted", "YES",
                "-planBusyCalendarsLater", "YES", *at_home(clock), *scene["route"],
            ], environment=clock)
            steps = json.loads((destination / "log.json").read_text())
            shot = next(step["step"] for step in steps if step["label"] == "shot store")
            raw = output / "raw/mac" / f"{scene_id}.png"
            shutil.copyfile(destination / f"{shot:03d}.png", raw)
            run([sys.executable, str(TOOL / "compose.py"), "--platform", "mac",
                 "--manifest", str(output / "manifest.json"), "--raw", str(raw),
                 "--output", str(output / "screenshots/mac" / raw.name), "--scene", scene_id])
    record_captures(output, "mac", product, captured_binary)


def capture_mac(manifest: dict, output: Path, skip_build: bool, mac_app: Path | None = None) -> None:
    if mac_app is not None:
        app = mac_app
    elif skip_build:
        app = MAC_DERIVED / "Build/Products/Debug" / MAC_APP
    else:
        app = build_mac(manifest)
    if app.name != MAC_APP:
        raise RuntimeError(f"The Mac capture runs {MAC_APP}, not {app.name}")
    app = app.resolve()
    if not app.exists():
        raise RuntimeError(f"Missing Mac build: {app}")
    check_modules(manifest, app / "Contents/Info.plist")
    raw_dir = output / "raw/mac"
    final_dir = output / "screenshots/mac"
    raw_dir.mkdir(parents=True, exist_ok=True)
    final_dir.mkdir(parents=True, exist_ok=True)
    forget_retired_scenes(manifest["mac_scenes"], raw_dir, final_dir)
    if manifest["capture"].get("mac_offscreen"):
        capture_mac_offscreen(manifest, output, app)
        return
    product = product_code(mac_executable(app))
    captured_binary = binary_hash(product)
    wake_assertion = subprocess.Popen(
        ["caffeinate", "-d", "-u", "-t", "120"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        for scene in manifest["mac_scenes"]:
            stop_mac_app(app)
            raw = raw_dir / f"{scene['id']}.png"
            final = final_dir / f"{scene['id']}.png"
            raw.unlink(missing_ok=True)
            run(
                [
                    "open", "-n", str(app), "--args", "--ui-audit", "--disable-icloud", STORE_CAPTURE,
                    "-ApplePersistenceIgnoreState", "YES",
                    "-planBusyCalendarsLater", "YES",
                    "--appearance", manifest["capture"].get("mac_appearance", "light"),
                    "--mac-section", scene["section"],
                    "--mac-window-size", manifest["capture"]["mac_window"],
                    "--modules", manifest["capture"].get("mac_modules", "workouts,food,notes,podcasts"),
                    *scene.get("route", []),
                ]
            )
            pid = mac_process_id(app)
            identifier = mac_window_id(pid, app)
            time.sleep(scene.get("settle_seconds", manifest["capture"]["settle_seconds"]))
            capture_mac_window(pid, identifier, raw)
            run(
                [
                    sys.executable, str(TOOL / "compose.py"), "--platform", "mac",
                    "--manifest", str(output / "manifest.json"),
                    "--raw", str(raw), "--output", str(final), "--scene", scene["id"],
                ]
            )
    finally:
        stop_mac_app(app)
        wake_assertion.terminate()
        wake_assertion.wait()

    record_captures(output, "mac", product, captured_binary)


def write_metadata(output: Path, manifest: dict) -> None:
    source = TOOL / manifest["flavour"].get("metadata", "metadata/en-US")
    destination = output / "metadata/en-US"
    destination.mkdir(parents=True, exist_ok=True)
    for path in source.iterdir():
        if path.is_file():
            shutil.copy2(path, destination / path.name)
    for filename in ("submission-checklist.md", "app-preview-storyboard.md"):
        override = source.parent / filename
        shutil.copy2(override if override.is_file() else TOOL / filename, output / filename)
    for extra in sorted(source.parent.glob("*.md")) if manifest["flavour"].get("metadata") else []:
        if extra.name in ("submission-checklist.md", "app-preview-storyboard.md"):
            continue
        shutil.copy2(extra, output / extra.name)
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


def replace_pngs(source: Path, destination: Path) -> None:
    destination.mkdir(parents=True, exist_ok=True)
    for stale in destination.glob("*.png"):
        stale.unlink()
    for image in sorted(source.glob("*.png")):
        shutil.copy2(image, destination / image.name)


def contact_sheet(
    source: Path,
    destination: Path,
    columns: int,
    cell: tuple[int, int],
    background: tuple[int, int, int],
) -> None:
    images = [Image.open(path).convert("RGB") for path in sorted(source.glob("*.png"))]
    if not images:
        return
    rows = (len(images) + columns - 1) // columns
    sheet = Image.new("RGB", (columns * cell[0], rows * cell[1]), background)
    for index, image in enumerate(images):
        sheet.paste(
            image.resize(cell, Image.Resampling.LANCZOS),
            ((index % columns) * cell[0], (index // columns) * cell[1]),
        )
    destination.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(destination, "PNG", optimize=True)


def publish_landing_assets(output: Path, platforms: tuple[str, ...], manifest: dict) -> None:
    assets = ROOT / manifest["flavour"].get("landing", "LandingPage/assets/screenshots")
    if "iphone" in platforms:
        replace_pngs(output / "raw/iphone", assets / "iphone/raw")
        replace_pngs(output / "screenshots/iphone-6.9", assets / "iphone/composed")
        contact_sheet(
            assets / "iphone/composed",
            assets / "contact-sheets/iphone.png",
            columns=4,
            cell=(330, 717),
            background=(251, 246, 234),
        )
    if "ipad" in platforms:
        replace_pngs(output / "raw/ipad", assets / "ipad/raw")
        replace_pngs(output / "screenshots/ipad-13", assets / "ipad/composed")
        contact_sheet(
            assets / "ipad/composed",
            assets / "contact-sheets/ipad.png",
            columns=3,
            cell=(688, 516),
            background=(251, 246, 234),
        )
    if "mac" in platforms:
        replace_pngs(output / "raw/mac", assets / "mac/raw")
        replace_pngs(output / "screenshots/mac", assets / "mac/composed")
        contact_sheet(
            assets / "mac/composed",
            assets / "contact-sheets/mac.png",
            columns=3,
            cell=(720, 450),
            background=(251, 246, 234),
        )
    if "watch" in platforms:
        replace_pngs(output / "raw/watch", assets / "watch/raw")
        replace_pngs(output / "screenshots/watch", assets / "watch/composed")
        contact_sheet(
            assets / "watch/composed",
            assets / "contact-sheets/watch.png",
            columns=3,
            cell=(416, 496),
            background=(0, 0, 0),
        )


def refresh_site_screenshots(output: Path, platforms: tuple[str, ...]) -> None:
    """Keep the served website's existing screenshot derivatives on these same captures."""
    mapping = {
        "iphone": {"phone-plan": "01-plan", "phone-routines": "04-routines", "phone-nutrition": "05-nutrition",
                   "phone-workouts": "07-workouts", "phone-listenmap": "08-listening", "phone-transcript": "09-transcripts"},
        "ipad": {"ipad-plan": "01-plan"},
        "mac": {"mac-plan": "01-plan", "mac-sleep": "03-sleep"},
        "watch": {"watch-workout": "01-workout", "watch-playing": "02-now-playing"},
    }
    for platform in platforms:
        for name, scene in mapping[platform].items():
            destination = ROOT / "LandingPage/site/assets/img" / (name + ".webp")
            with Image.open(destination) as previous:
                width = previous.width
            with Image.open(output / "raw" / platform / (scene + ".png")) as capture:
                size = (width, round(width*capture.height/capture.width))
                capture.convert("RGB").resize(size, Image.Resampling.LANCZOS).save(destination, "WEBP", quality=88, method=6)


def clean_output(output: Path) -> None:
    if output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--flavour", choices=sorted(p.stem for p in FLAVOURS.glob("*.json")),
                        help="another listing's set (flavours/<name>.json), such as calendar-only")
    parser.add_argument("--output", type=Path,
                        help="default AppStore/Generated, or the flavour's own folder")
    parser.add_argument("--platform", choices=("all", "iphone", "ipad", "watch", "mac"), default="all")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--keep-output", action="store_true")
    parser.add_argument("--ios-app", type=Path,
                        help="an iOS simulator build of Banana.app to use instead of building one")
    parser.add_argument("--ios-udid",
                        help="the simulator to use for a single --platform iphone or ipad run")
    parser.add_argument("--mac-app", type=Path,
                        help=f"a signed {MAC_APP} to use instead of building one")
    args = parser.parse_args()
    manifest = load_manifest(args.flavour)
    args.output = args.output or ROOT / manifest["flavour"].get("output", "AppStore/Generated")
    if not args.keep_output:
        clean_output(args.output)
    else:
        args.output.mkdir(parents=True, exist_ok=True)
    write_metadata(args.output, manifest)
    run([sys.executable, str(TOOL / "brand.py"), "--output", str(args.output)])
    platforms = ("watch", "mac", "ipad", "iphone") if args.platform == "all" else (args.platform,)
    platforms = tuple(p for p in platforms if f"{p}_scenes" in manifest)
    if not platforms:
        parser.error(f"the {manifest['flavour']['name']} set has no {args.platform} scenes")
    if args.ios_udid and args.platform not in ("iphone", "ipad"):
        parser.error("--ios-udid goes with --platform iphone or --platform ipad")
    udid = args.ios_udid
    capture = {
        "watch": lambda: capture_watch(manifest, args.output, args.skip_build),
        "mac": lambda: capture_mac(manifest, args.output, args.skip_build, args.mac_app),
        "ipad": lambda: capture_ipad(manifest, args.output, args.skip_build, args.ios_app, udid),
        "iphone": lambda: capture_iphone(manifest, args.output, args.skip_build, args.ios_app, udid),
    }
    for platform in platforms:
        capture[platform]()
    publish_landing_assets(args.output, platforms, manifest)
    if manifest["flavour"]["name"] == "full":
        refresh_site_screenshots(args.output, platforms)
    if (args.output / "raw/mac/01-plan.png").exists() and (args.output / "raw/iphone/01-plan.png").exists():
        run([sys.executable, str(TOOL / "creative.py"), "--output", str(args.output)])
    for platform in platforms:
        run([sys.executable, str(TOOL / "validate.py"), str(args.output), "--platform", platform,
             "--manifest", str(args.output / "manifest.json")])
    print(f"\nApp Store package generated at {args.output}")


if __name__ == "__main__":
    main()
