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


def history_windows(rows, classified, window_size=44):
    by_chat = collections.defaultdict(list)
    for page in rows:
        for row in page:
            key = row["ChatJID"], row["MsgID"]
            needs_history = empty(row) and not row.get("PayloadKind") and key not in classified
            by_chat[key[0]].append((key[1], needs_history))
    for chat, messages in by_chat.items():
        covered = -1
        for index, (_, missing) in enumerate(messages):
            if index and missing and index > covered:
                yield chat, messages[index - 1][0]
                covered = index - 1 + window_size


def request_history(helper, store, pages, classified):
    requests = 0
    failures = 0
    consecutive_failures = 0
    for chat, anchor in list(history_windows(pages, classified)):
        process = subprocess.run([helper, "--store", store, "--json", "history", "backfill",
                                  "--chat", chat, "--before-id", anchor, "--count", "50",
                                  "--wait", "15s", "--idle-exit", "1s"], capture_output=True)
        requests += 1
        if process.returncode:
            failures += 1
            consecutive_failures += 1
            if consecutive_failures == 3:
                break
        else:
            consecutive_failures = 0
    return {"historyWindowsRequested": requests, "historyWindowsFailed": failures}


def chat_aliases(rows, read):
    chats = sorted({row["ChatJID"] for row in rows if empty(row)
                    and row["ChatJID"].endswith(("@lid", "@s.whatsapp.net"))})
    aliases = {}
    for start in range(0, len(chats), 100):
        for pair in read("contacts", "resolve", *chats[start:start + 100]):
            if pair.get("resolved"):
                phone, lid = pair["jid"], pair["lid"]
                aliases.update({phone: lid, lid: phone})
    return aliases


def repair(store, desktop, owner, pages, apply, verified=None, read=None):
    if not owner or not owner.endswith("@s.whatsapp.net") or desktop_owner(desktop) != owner:
        raise ValueError("The linked and desktop WhatsApp accounts must match.")
    source = sqlite3.connect((desktop / "ChatStorage.sqlite").as_uri() + "?mode=ro", uri=True)
    counts = collections.Counter()
    classified = {}
    seen = set()
    source.execute("BEGIN")
    try:
        aliases = {}
        for rows in pages:
            if read:
                aliases.update(chat_aliases([r for r in rows if r["ChatJID"] not in aliases], read))
            for row in rows:
                key = row["ChatJID"], row["MsgID"]
                if key in seen or not empty(row):
                    continue
                seen.add(key)
                matches = source.execute(LOOKUP, key[::-1]).fetchall()
                alternate = aliases.get(key[0])
                equivalents = source.execute(LOOKUP, (key[1], alternate)).fetchall() if alternate else []
                kind = None
                if len(matches) + len(equivalents) == 1:
                    kind = classify((matches or equivalents)[0], desktop)
                    if equivalents and kind in {"desktopText", "desktopPhoto", "desktopSticker"}:
                        kind = None
                if kind:
                    classified[key] = kind
                    counts[kind.partition(":")[0]] += 1
                elif row.get("PayloadKind"):
                    counts["connectorClassified"] += 1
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
    if verified is not None:
        verified.update(classified)
    return dict(placeholders=len(seen), **counts)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--store", required=True, type=Path)
    p.add_argument("--helper", required=True, type=Path)
    p.add_argument("--apply", action="store_true")
    p.add_argument("--request-history", action="store_true",
                   help="request missing history windows from the linked phone")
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
    classified = set()
    report = repair(args.store, desktop, owner, pages(), args.apply, classified, read)
    if args.request_history and report.get("unknown"):
        requests = request_history(args.helper, args.store, pages(), classified)
        report = repair(args.store, desktop, owner, pages(), args.apply, read=read)
        report.update(requests)
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
