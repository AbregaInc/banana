import argparse
import hashlib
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
BUSY_GROUP = "2@g.us"
BUSY_MESSAGES = 96
BUSY_LAST = "See you at the north gate at seven."
BUSY_FOUND = (41, "The gate code for the lower lot is 4417.")
BUSY_PEOPLE = [
    ("15550100101@s.whatsapp.net", "Noor Haddad"),
    ("15550100102@s.whatsapp.net", "Sam Rivera"),
    ("301@lid", "Lena Park"),
    ("302@lid", "Omar Aziz"),
    ("15550100105@s.whatsapp.net", "Mia Chen"),
    ("15550100106@s.whatsapp.net", "Tariq Bell"),
]
BUSY_PHOTOS = {12: (1200, 900), 31: (900, 1200), 52: (1200, 900), 70: (1000, 1000), 85: (900, 1200), 92: (1200, 800)}
UNREAD_GROUP = "3@g.us"
UNREAD_MESSAGES = 40
UNREAD_COUNT = 10
UNREAD_PHOTOS = {12: (1200, 900), 27: (900, 1200), 33: (1200, 900)}
UNREAD_RECORDS = {28: "stub:GROUP_PARTICIPANT_ADD", 31: "protocolMessage:GROUP_MEMBER_LABEL_CHANGE"}
UNREAD_OUTGOING = {5, 14, 30}
UNREAD_REACTION = (34, "unread-032")
RECENT_GROUP = "4@g.us"
RECENT_MESSAGES = 24
RECENT_COUNT = 2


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
        seed_busy_group(db, whatsapp, now - 600)
        db.execute("INSERT OR IGNORE INTO groups(jid,name,owner_jid,updated_at) VALUES (?,?,?,?)",
                   (BUSY_GROUP, "Trail club", OWNER, now))
        for member in [OWNER, *(jid for jid, _ in BUSY_PEOPLE)]:
            db.execute("INSERT OR IGNORE INTO group_participants(group_jid,user_jid,updated_at) VALUES (?,?,?)",
                       (BUSY_GROUP, member, now))
        seed_unread_group(db, whatsapp, now - 1200)
        seed_recent_group(db, now - 1800)
    (whatsapp / "linked").write_text(OWNER)


def fixture_photo(folder, name, seed, size):
    path = folder / f"{name}.jpg"
    width, height = size
    run("magick", "-size", f"{width}x{height}", "-seed", str(seed), "plasma:fractal", "-quality", "70", str(path))
    data = path.read_bytes()
    return path, hashlib.sha256(data).digest(), len(data)


def insert_photo(db, chat, chat_name, msg_id, sender, name, stamp, outgoing, photo):
    path, digest, length = photo
    db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,from_me,"
               "media_type,mime_type,filename,file_sha256,file_length,local_path,downloaded_at) "
               "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
               (chat, chat_name, msg_id, sender, name, stamp, outgoing, "image", "image/jpeg",
                path.name, digest, length, str(path), stamp))


def insert_text(db, chat, chat_name, msg_id, sender, name, stamp, outgoing, body):
    db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,"
               "sender_name,ts,from_me,text,display_text) VALUES (?,?,?,?,?,?,?,?,?)",
               (chat, chat_name, msg_id, sender, name, stamp, outgoing, body, body))


def seed_busy_group(db, whatsapp, latest):
    db.execute("INSERT OR REPLACE INTO chats(jid,name,kind,last_message_ts,unread,unread_count) "
               "VALUES (?,?,?,?,0,0)", (BUSY_GROUP, "Trail club", "group", latest))
    media = whatsapp / "fixture-media"
    media.mkdir(exist_ok=True)
    lines = ["Who is bringing the map?", "I can drive two people from the station.",
             "The forecast says dry until noon, then a chance of showers on the ridge, so pack a light shell.",
             "Count me in.", "Parking fills up early on weekends.",
             "Does anyone have a spare headlamp? Mine died on the last night run and I have not replaced it yet."]
    for index in range(BUSY_MESSAGES):
        msg_id = f"busy-{index:03}"
        stamp = latest - 120 * (BUSY_MESSAGES - 1 - index)
        outgoing = index % 9 == 4
        sender, name = ("", "") if outgoing else BUSY_PEOPLE[index % len(BUSY_PEOPLE)]
        body = BUSY_LAST if index == BUSY_MESSAGES - 1 else lines[index % len(lines)]
        if index == BUSY_FOUND[0]:
            body = BUSY_FOUND[1]
        if index in BUSY_PHOTOS:
            photo = fixture_photo(media, msg_id, index, BUSY_PHOTOS[index])
            insert_photo(db, BUSY_GROUP, "Trail club", msg_id, sender, name, stamp, outgoing, photo)
            continue
        insert_text(db, BUSY_GROUP, "Trail club", msg_id, sender, name, stamp, outgoing, body)


def seed_unread_group(db, whatsapp, latest):
    db.execute("INSERT OR REPLACE INTO chats(jid,name,kind,last_message_ts,unread,unread_count) "
               "VALUES (?,?,?,?,1,?)", (UNREAD_GROUP, "Book club", "group", latest, UNREAD_COUNT))
    media = whatsapp / "fixture-media"
    media.mkdir(exist_ok=True)
    lines = ["Chapter four ends on a cliffhanger.", "I am halfway through and enjoying it.",
             "Can we meet at the library on Thursday evening instead of Wednesday?",
             "The audiobook narrator is excellent.", "Who is choosing the next book?"]
    for index in range(UNREAD_MESSAGES):
        msg_id = f"unread-{index:03}"
        stamp = latest - 120 * (UNREAD_MESSAGES - 1 - index)
        outgoing = index in UNREAD_OUTGOING
        sender, name = ("", "") if outgoing else BUSY_PEOPLE[index % len(BUSY_PEOPLE)]
        if index in UNREAD_RECORDS:
            db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,from_me,"
                       "display_text,banana_payload_kind) VALUES (?,?,?,?,?,?,0,?,?)",
                       (UNREAD_GROUP, "Book club", msg_id, sender, name, stamp, "(message)", UNREAD_RECORDS[index]))
        elif index == UNREAD_REACTION[0]:
            db.execute("INSERT OR REPLACE INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,from_me,"
                       "text,display_text,reaction_to_id,reaction_emoji) VALUES (?,?,?,?,?,?,0,'','',?,?)",
                       (UNREAD_GROUP, "Book club", msg_id, sender, name, stamp, UNREAD_REACTION[1], "\N{THUMBS UP SIGN}"))
        elif index in UNREAD_PHOTOS:
            photo = fixture_photo(media, msg_id, 100 + index, UNREAD_PHOTOS[index])
            insert_photo(db, UNREAD_GROUP, "Book club", msg_id, sender, name, stamp, outgoing, photo)
        else:
            insert_text(db, UNREAD_GROUP, "Book club", msg_id, sender, name, stamp, outgoing, lines[index % len(lines)])


def seed_recent_group(db, latest):
    db.execute("INSERT OR REPLACE INTO chats(jid,name,kind,last_message_ts,unread,unread_count) "
               "VALUES (?,?,?,?,1,?)", (RECENT_GROUP, "Choir", "group", latest, RECENT_COUNT))
    lines = ["Rehearsal moves to the small hall.", "Bring the new scores, please.",
             "The alto line in bar twelve is tricky.", "See everyone on Tuesday."]
    for index in range(RECENT_MESSAGES):
        outgoing = index % 6 == 3 and index < RECENT_MESSAGES - RECENT_COUNT
        sender, name = ("", "") if outgoing else BUSY_PEOPLE[index % len(BUSY_PEOPLE)]
        insert_text(db, RECENT_GROUP, "Choir", f"recent-{index:03}", sender, name,
                    latest - 180 * (RECENT_MESSAGES - 1 - index), outgoing, lines[index % len(lines)])




def capture(device, name, output, accessibility):
    seed(device)
    scenes = [
        ("Reference", "notes", [], "no notes yet"),
        ("Inbox", "mail", [], "study group"),
        ("Focus", "mail", ["--messages-focus-settings"], "all inbox emails"),
        ("Conversation", "mail", ["--messages-open-chat", GROUP], "will read them today"),
        ("Inspector", "mail", ["--messages-open-chat", BUSY_GROUP, "--messages-review-inspector"], ("7 members", "archive")),
        ("Media", "mail", ["--messages-open-chat", GROUP, "--messages-review-media"], "trail map for saturday"),
        ("Newsletter", "mail", ["--mail-open", "newsletter"], "quiet return of plain text"),
        ("Secondary", "mail", ["-messagesInboxLane", "secondary"], "secondary is empty"),
        ("Search", "mail", ["--shell-query", "reading"], "weekly reading"),
    ]
    if accessibility:
        appearance = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        scenes.insert(3, ("Large Inbox", "mail", appearance, "noor haddad"))
        scenes.append(("Large Conversation", "mail", [*appearance, "--messages-open-chat", GROUP], "here is the reading"))
    for scene, tab, args, expected in scenes:
        if accessibility:
            sim("ui", device, "appearance", "dark" if scene.startswith("Large ") else "light")
        launch(device, tab, *args)
        picture = output / f"{name} {scene}.png"
        deadline = time.monotonic() + 45
        while True:
            sim("io", device, "screenshot", str(picture))
            text = " ".join(run("tesseract", str(picture), "stdout", "--psm", "11").lower().split())
            checks = (expected,) if isinstance(expected, str) else expected
            if all(check in text for check in checks):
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
