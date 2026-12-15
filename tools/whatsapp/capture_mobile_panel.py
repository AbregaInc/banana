import argparse
import os
import pathlib
import plistlib
import sqlite3
import subprocess
import tempfile
import time


BUNDLE = "org.example.banana.messages.panelreview"
GROUP = "1@g.us"
OWNER = "1@s.whatsapp.net"


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def sim(*args):
    return run("xcrun", "simctl", *args)


def launch(device, section, *args):
    sim("launch", "--terminate-running-process", device, BUNDLE, "--ui-preview", "--tab",
        section, "--mail-fixtures", "--messages-lanes", "--disable-icloud", *args)


def seed(device):
    container = pathlib.Path(sim("get_app_container", device, BUNDLE, "data"))
    whatsapp = container / "Library/Application Support/WhatsApp"
    whatsapp.mkdir(parents=True, exist_ok=True)
    (whatsapp / "linked").write_text(OWNER)
    launch(device, "mail")
    database = whatsapp / "wacli.db"
    deadline = time.monotonic() + 45
    while not database.exists():
        if time.monotonic() >= deadline:
            raise RuntimeError("The fixture archive did not open")
        time.sleep(0.5)
    sim("terminate", device, BUNDLE)
    now = int(time.time())
    with sqlite3.connect(database) as db:
        db.execute("INSERT OR REPLACE INTO chats(jid,name,kind,last_message_ts,unread,unread_count) "
                   "VALUES (?,?,?,?,1,1)", (GROUP, "Study group", "group", now))
        bodies = ["The updated notes are ready.", "Thanks, I will read them today.",
                  "Here is the reading list: https://example.org/reading"]
        for index, body in enumerate(bodies):
            outgoing = index == 1
            db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,"
                       "sender_name,ts,from_me,text,display_text) VALUES (?,?,?,?,?,?,?,?,?)",
                       (GROUP, "Study group", str(index), "" if outgoing else "2@lid",
                        "" if outgoing else "Noor Haddad", now - 60 * (2 - index), outgoing, body, body))
        records = [("blank", now - 90, None), ("joined", now - 30, "stub:GROUP_PARTICIPANT_ADD")]
        for name, stamp, kind in records:
            db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,ts,from_me,"
                       "display_text,banana_payload_kind) VALUES (?,?,?,?,?,0,?,?)",
                       (GROUP, "Study group", name, OWNER, stamp, "(message)", kind))
    (whatsapp / "linked").write_text(OWNER)


def capture(device, name, output, accessibility):
    seed(device)
    scenes = [
        ("Reference", "notes", [], "no notes yet"),
        ("Inbox", "mail", [], "study group"),
        ("Conversation", "mail", ["--messages-open-chat", GROUP], "will read them today"),
        ("Newsletter", "mail", ["--mail-open", "newsletter"], "quiet return of plain text"),
        ("Secondary", "mail", ["-messagesInboxLane", "secondary"], "no conversations"),
        ("Search", "mail", ["--shell-query", "reading"], "weekly reading"),
    ]
    if accessibility:
        appearance = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        scenes += [
            ("Large Inbox", "mail", appearance, "noor haddad"),
            ("Large Conversation", "mail", [*appearance, "--messages-open-chat", GROUP], "will read them today"),
        ]
    for scene, tab, args, expected in scenes:
        if scene == "Large Inbox":
            sim("ui", device, "appearance", "dark")
        launch(device, tab, *args)
        picture = output / f"{name} {scene}.png"
        deadline = time.monotonic() + 45
        while True:
            sim("io", device, "screenshot", str(picture))
            text = " ".join(run("tesseract", str(picture), "stdout", "--psm", "11").lower().split())
            if expected in text:
                time.sleep(0.6)
                sim("io", device, "screenshot", str(picture))
                break
            if time.monotonic() >= deadline:
                raise RuntimeError(f"{name} {scene} never showed {expected!r}")
            time.sleep(1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("--phone", required=True)
    parser.add_argument("--pad", required=True)
    parser.add_argument("--accessibility", action="store_true")
    parser.add_argument("--interactions", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as work:
        app = pathlib.Path(work) / "Panel Review.app"
        run("ditto", str(args.app), str(app))
        info = app / "Info.plist"
        properties = plistlib.loads(info.read_bytes())
        properties["CFBundleIdentifier"] = BUNDLE
        info.write_bytes(plistlib.dumps(properties, fmt=plistlib.FMT_BINARY))
        run("codesign", "--force", "--deep", "--sign", "-", str(app))
        for device, name in [(args.phone, "iPhone"), (args.pad, "iPad")]:
            original_style = sim("ui", device, "appearance").split()[-1]
            sim("install", device, str(app))
            try:
                capture(device, name, args.output, args.accessibility)
                if args.interactions and name == "iPhone":
                    subprocess.run([
                        "zsh", "-c", 'source tools/config.sh && banana_xcode "$@"', "review",
                        "-scheme", "BananaUITests", "-configuration", "Debug", "-destination",
                        "platform=iOS Simulator,id=" + device, "-derivedDataPath", ".build/messages",
                        "-parallel-testing-enabled", "NO", "-only-testing:BananaUITests/MobileMessagesInteractionTests", "test",
                    ], env={**os.environ, "TEST_RUNNER_BANANA_MIXED_INBOX_REVIEW": "1"}, check=True)
            finally:
                if args.accessibility and original_style in {"light", "dark"}:
                    sim("ui", device, "appearance", original_style)
                sim("uninstall", device, BUNDLE)


if __name__ == "__main__":
    main()
