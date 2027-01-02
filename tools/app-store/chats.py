#!/usr/bin/env python3
import argparse
import datetime
import json
import os
import pathlib
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from zoneinfo import ZoneInfo

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import generate

BUNDLE = "org.example.banana.messages.store"
OWNER = "1@s.whatsapp.net"
GROUP = "1@g.us"
TITLE = "Design group"
JANE = ("15550100101@s.whatsapp.net", "Jane Park")
SAM = ("15550100102@s.whatsapp.net", "Sam Lee")
LINES = [
    (JANE, "The updated screens are ready."),
    (JANE, "Could we go through them before Thursday?"),
    (None, "Thanks, I’ll review them today."),
    (SAM, "I can bring the printed sketches to the studio."),
    (None, "Tuesday at 2 works for me if you’re both free."),
    (JANE, "Tuesday is good."),
    (SAM, "Works for me too. See you then!"),
]


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()


def clock():
    return generate.scene_clock({"route": []})


def last_message(morning, now):
    shown = now.astimezone(ZoneInfo(morning["TZ"])).replace(hour=9, minute=36, second=0, microsecond=0)
    return int(min(shown, now - datetime.timedelta(minutes=5)).timestamp())


def presented(values):
    return {**values, "CFBundleIdentifier": BUNDLE, "CFBundleDisplayName": "Banana", "CFBundleName": "Banana"}


def launch(udid, morning, *args):
    generate.run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE, "--ui-preview",
                  "--ui-audit", "--tab", "mail", "--mail-fixtures", "--messages-lanes", "--disable-icloud",
                  generate.STORE_CAPTURE, "-finishSetupDismissed", "YES", *generate.at_home(morning), *args],
                 environment={f"SIMCTL_CHILD_{key}": value for key, value in morning.items()})


def seed(udid, morning):
    store = pathlib.Path(sim("get_app_container", udid, BUNDLE, "data")) / "Library/Application Support/WhatsApp"
    store.mkdir(parents=True, exist_ok=True)
    (store / "linked").write_text(OWNER)
    launch(udid, morning)
    database = store / "wacli.db"
    deadline = time.monotonic() + 60
    while not database.exists():
        if time.monotonic() > deadline:
            raise RuntimeError("The sample chats did not open")
        time.sleep(0.5)
    time.sleep(2)
    sim("terminate", udid, BUNDLE)
    latest = last_message(morning, datetime.datetime.now(datetime.timezone.utc))
    with sqlite3.connect(database) as db:
        db.execute("INSERT OR REPLACE INTO chats(jid,name,kind,last_message_ts,unread,unread_count) VALUES (?,?,?,?,0,0)",
                   (GROUP, TITLE, "group", latest))
        for index, (sender, text) in enumerate(LINES):
            jid, name = sender or ("", "")
            db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,from_me,"
                       "text,display_text) VALUES (?,?,?,?,?,?,?,?,?)",
                       (GROUP, TITLE, f"store-{index}", jid, name, latest - 60 * (len(LINES) - 1 - index),
                        sender is None, text, text))
    (store / "linked").write_text(OWNER)


def capture(platform, source, udid, raw):
    generate.boot(udid)
    morning = clock()
    generate.deterministic_status_bar(udid, morning)
    generate.run(["xcrun", "simctl", "terminate", udid, generate.BUNDLE_ID], check=False)
    if platform == "ipad":
        emulator = [os.environ.get("ORCA_CLI_COMMAND", "orca"), "emulator"]
        target = ["--device", udid, "--worktree", "path:" + str(generate.ROOT), "--json"]
        generate.run([*emulator, "attach", *target])
        generate.run([*emulator, "rotate", "landscape_left", *target])
    sim("ui", udid, "appearance", "light")
    with tempfile.TemporaryDirectory() as work:
        app = pathlib.Path(work) / "Chats.app"
        shutil.copytree(source, app, symlinks=True)
        info = app / "Info.plist"
        values = presented(plistlib.loads(info.read_bytes()))
        info.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
        subprocess.check_call(["codesign", "--force", "--deep", "--sign", "-", str(app)])
        sim("install", udid, str(app))
    try:
        seed(udid, morning)
        launch(udid, morning, "--messages-open-chat", GROUP)
        generate.settled_screenshot(udid, raw, 12)
    finally:
        sim("uninstall", udid, BUNDLE)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--platform", choices=("iphone", "ipad", "mac"), required=True)
    parser.add_argument("--ios-app", type=pathlib.Path)
    parser.add_argument("--ios-udid")
    args = parser.parse_args()
    manifest = generate.load_manifest("whatsapp-launch")
    output = generate.ROOT / manifest["flavour"]["output"]
    raw = output / "raw" / args.platform / "01-chats.png"
    raw.parent.mkdir(parents=True, exist_ok=True)
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    if args.platform == "mac":
        with tempfile.TemporaryDirectory() as work:
            subprocess.check_call(["sh", "tools/mac-messages-layout-tests/gallery.sh", work], cwd=generate.ROOT,
                                  env={**os.environ, "BANANA_GALLERY_STATES": "store-chat"})
            shutil.copyfile(pathlib.Path(work) / "store-chat-light.png", raw)
    else:
        capture(args.platform, args.ios_app, args.ios_udid, raw)
    folder = {"iphone": "iphone-6.9", "ipad": "ipad-13", "mac": "mac"}[args.platform]
    final = output / "screenshots" / folder / raw.name
    subprocess.check_call([sys.executable, str(generate.TOOL / "compose.py"), "--platform", args.platform,
                           "--manifest", str(output / "manifest.json"), "--raw", str(raw),
                           "--output", str(final), "--scene", "01-chats"])


if __name__ == "__main__":
    main()
