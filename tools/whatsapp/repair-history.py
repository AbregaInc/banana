import argparse
import collections
import json
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess


SCHEMA = """CREATE TABLE IF NOT EXISTS history_classification
(chat TEXT NOT NULL, id TEXT NOT NULL, source TEXT NOT NULL, kind TEXT NOT NULL,
 PRIMARY KEY(chat,id,source)) WITHOUT ROWID"""
LOOKUP = """SELECT m.ZMESSAGETYPE, m.ZGROUPEVENTTYPE, length(m.ZTEXT),
 i.ZMEDIALOCALPATH FROM ZWAMESSAGE m JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
 LEFT JOIN ZWAMEDIAITEM i ON i.Z_PK=m.ZMEDIAITEM
 WHERE m.ZSTANZAID=? AND c.ZCONTACTJID=? LIMIT 2"""


def desktop_owner(root):
    prefs = root / "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist"
    with prefs.open("rb") as stream:
        return plistlib.load(stream).get("OwnJabberID")


def empty(row):
    return (row.get("DisplayText") in (None, "", "(message)")
            and not any(row.get(k) for k in ("Revoked", "DeletedForMe", "Text", "MediaType",
                                              "MediaCaption", "Filename", "ReactionToID")))


def classify(row, root):
    kind, event, text_length, relative = row
    if kind == 6:
        return f"group:{event}"
    if kind == 10:
        return "notice"
    if kind == 14:
        return "deleted"
    if kind in (0, 7) and text_length:
        return "desktopText"
    if kind in (1, 15) and relative:
        directory = (root / "Message/Media").resolve()
        file = (root / "Message" / relative).resolve()
        if file.is_relative_to(directory) and file.is_file():
            return "desktopPhoto" if kind == 1 else "desktopSticker"
    return None


def repair(store, desktop, owner, pages, apply):
    if not owner or not owner.endswith("@s.whatsapp.net") or desktop_owner(desktop) != owner:
        raise ValueError("The linked and desktop WhatsApp accounts must match.")
    source = sqlite3.connect((desktop / "ChatStorage.sqlite").as_uri() + "?mode=ro", uri=True)
    counts = collections.Counter()
    classified = {}
    seen = set()
    source.execute("BEGIN")
    try:
        for rows in pages:
            for row in rows:
                key = row["ChatJID"], row["MsgID"]
                if key in seen or not empty(row):
                    continue
                seen.add(key)
                matches = source.execute(LOOKUP, key[::-1]).fetchall()
                kind = classify(matches[0], desktop) if len(matches) == 1 else None
                if kind:
                    classified[key] = kind
                    counts[kind.partition(":")[0]] += 1
                else:
                    counts["unknown"] += 1
    finally:
        source.close()
    if desktop_owner(desktop) != owner:
        raise ValueError("Desktop account changed during repair.")
    if apply:
        with sqlite3.connect(store / "banana-history.sqlite", timeout=10) as output:
            output.execute(SCHEMA)
            output.execute("DELETE FROM history_classification WHERE source='desktop'")
            output.executemany("INSERT INTO history_classification VALUES (?,?,'desktop',?)",
                               ((chat, mid, kind) for (chat, mid), kind in classified.items()))
    return dict(placeholders=len(seen), **counts)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--store", required=True, type=Path)
    p.add_argument("--helper", required=True, type=Path)
    p.add_argument("--apply", action="store_true")
    args = p.parse_args()
    os.umask(0o077)
    desktop = Path.home() / "Library/Group Containers/group.net.whatsapp.WhatsApp.shared"

    def read(*command):
        result = json.loads(subprocess.check_output(
            [args.helper, "--store", args.store, "--read-only", "--json", *command], stderr=subprocess.PIPE))
        if not result["success"]:
            raise RuntimeError("Archive query failed")
        return result["data"]

    def pages():
        cursor = None
        while True:
            extra = ["--cursor", cursor] if cursor else []
            data = read("messages", "list", "--limit", "1000", *extra)
            yield data.get("messages") or []
            page = data.get("page") or {}
            if not page.get("has_more"):
                return
            following = page.get("next_cursor")
            if not following or following == cursor:
                raise ValueError("Invalid archive cursor")
            cursor = following

    owner = read("auth", "status")["linked_jid"]
    print(json.dumps(repair(args.store, desktop, owner, pages(), args.apply), sort_keys=True))


if __name__ == "__main__":
    main()
