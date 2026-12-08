import argparse
import collections
import contextlib
import fcntl
import os
import pathlib
import plistlib
import re
import sqlite3

JID = re.compile(r"[0-9]+(?:-[0-9]+)?@(s\.whatsapp\.net|lid|g\.us)\Z")
INSERT = """INSERT INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,content_ts,from_me,text,display_text)
VALUES(?,?,?,?,?,?,?,?,?,?)"""
HISTORY = """SELECT c.ZCONTACTJID,m.ZSTANZAID,m.ZISFROMME,m.ZMESSAGEDATE,m.ZTEXT,g.ZMEMBERJID,m.ZPUSHNAME
FROM ZWAMESSAGE m JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK=m.ZGROUPMEMBER AND g.ZCHATSESSION=c.Z_PK
WHERE c.ZHIDDEN=0 AND c.ZREMOVED=0 AND c.ZSESSIONTYPE IN (0,1)
AND m.ZMESSAGETYPE IN (0,7) AND length(m.ZTEXT)>0 AND length(m.ZSTANZAID)>0
AND m.ZMESSAGEDATE>0 AND m.ZISFROMME IN (0,1) ORDER BY m.Z_PK"""
EXISTING = "SELECT 1 FROM messages WHERE chat_jid=? AND msg_id=?"
PURGED = "SELECT 1 FROM message_payload_purges WHERE chat_jid=? AND msg_id=?"
RESTRICTED = "SELECT 1 FROM history_classification WHERE chat=? AND id=? AND source='restriction'"


def database(path, mode):
    return contextlib.closing(sqlite3.connect(path.resolve().as_uri() + "?mode=" + mode, uri=True))


def import_rows(archive, desktop, history, owner, pairs):
    pairs = list(pairs)
    alternate = dict(pairs + [(b, a) for a, b in pairs])
    chats = dict(archive.execute("SELECT jid,name FROM chats WHERE kind IN ('dm','group')"))
    counts = collections.Counter()
    for jid, mid, mine, stamp, text, member, push in desktop.execute(HISTORY):
        if not JID.fullmatch(jid or ""):
            continue
        alias = alternate.get(jid)
        keys = [jid, alias] if alias else [jid]
        targets = [key for key in keys if key in chats]
        if len(targets) != 1:
            counts["unmapped_or_ambiguous"] += 1
            continue
        target = targets[0]
        sender = owner if mine else member if jid.endswith("@g.us") else target
        if not JID.fullmatch(sender or "") or sender.endswith("@g.us"):
            counts["unknown_sender"] += 1
            continue
        if any(archive.execute(EXISTING, (key, mid)).fetchone() for key in keys):
            counts["already_present"] += 1
            continue
        if any(archive.execute(PURGED, (key, mid)).fetchone() or
               (history and history.execute(RESTRICTED, (key, mid)).fetchone()) for key in keys):
            counts["restricted"] += 1
            continue
        timestamp = int(stamp + 978307200)
        archive.execute(INSERT, (target, chats[target], mid, sender, push, timestamp, timestamp, mine, text, text))
        counts["added"] += 1
    return counts


def ingest(store, desktop, apply, backup):
    with (store / "LOCK").open("r") as lock, contextlib.ExitStack() as stack:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        connect = lambda path, mode: stack.enter_context(database(path, mode))
        session = connect(store / "session.db", "ro")
        owners = list(session.execute("SELECT jid FROM whatsmeow_device"))
        native = plistlib.loads((desktop / "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist").read_bytes()).get("OwnJabberID")
        if len(owners) != 1 or not native or re.sub(r":\d+(?=@)", "", owners[0][0]) != native:
            raise ValueError("Desktop and connector account identities must match")
        pairs = [(p + "@s.whatsapp.net", l + "@lid") for l, p in session.execute("SELECT lid,pn FROM whatsmeow_lid_map")]
        archive = connect(store / "wacli.db", "rw")
        archive.execute("PRAGMA foreign_keys=ON")
        if apply:
            if not backup:
                raise ValueError("Supply a new backup path")
            fd = os.open(backup, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            os.close(fd)
            archive.backup(connect(backup, "rw"))
        source = connect(desktop / "ChatStorage.sqlite", "ro")
        path = store / "banana-history.sqlite"
        history = connect(path, "ro") if path.exists() else None
        archive.execute("BEGIN IMMEDIATE")
        counts = import_rows(archive, source, history, native, pairs)
        if archive.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError("Archive integrity check failed")
        if apply:
            archive.commit()
        else:
            archive.rollback()
        return dict(counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--store", required=True, type=pathlib.Path)
    parser.add_argument("--desktop", required=True, type=pathlib.Path)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--backup", type=pathlib.Path)
    args = parser.parse_args()
    print(ingest(args.store, args.desktop, args.apply, args.backup))
