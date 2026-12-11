import argparse
import collections
import contextlib
import fcntl
import hashlib
import json
import mimetypes
import sys
import tempfile
import time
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


MEDIA = {1:"image", 2:"video", 3:"audio", 8:"document", 11:"gif", 15:"sticker"}
EVENTS = {(6,2):"stub:GROUP_PARTICIPANT_ADD", (6,7):"stub:GROUP_PARTICIPANT_REMOVE",
          (6,9):"stub:GROUP_PARTICIPANT_CHANGE_NUMBER", (6,15):"stub:GROUP_PARTICIPANT_INVITE",
          (10,2):"stub:E2E_ENCRYPTED", (10,58):"stub:PINNED_MESSAGE_IN_CHAT",
          (10,69):"stub:CHANGE_USERNAME", (10,91):"stub:CHANGE_LIMIT_SHARING"}
NATIVE_ROWS = """SELECT c.ZCONTACTJID,m.ZSTANZAID,m.ZISFROMME,m.ZMESSAGEDATE,g.ZMEMBERJID,m.ZPUSHNAME,
m.ZMESSAGETYPE,m.ZGROUPEVENTTYPE,i.ZMEDIALOCALPATH,i.ZTITLE,i.ZVCARDSTRING,i.ZVCARDNAME,i.ZLATITUDE,i.ZLONGITUDE
FROM ZWAMESSAGE m JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK=m.ZGROUPMEMBER AND g.ZCHATSESSION=c.Z_PK
LEFT JOIN ZWAMEDIAITEM i ON i.Z_PK=m.ZMEDIAITEM
WHERE c.ZHIDDEN=0 AND c.ZREMOVED=0 AND c.ZSESSIONTYPE IN (0,1) AND m.ZMESSAGETYPE NOT IN (0,7)
AND length(m.ZSTANZAID)>0 AND m.ZMESSAGEDATE>0 AND m.ZISFROMME IN (0,1) ORDER BY m.Z_PK"""
EXISTING_MEDIA = """SELECT media_type,local_path,file_sha256,deleted_for_me,revoked,payload_purged_at,banana_payload_kind
FROM messages WHERE chat_jid=? AND msg_id=?"""
SAVE_MEDIA = """UPDATE messages SET local_path=?,file_sha256=?,file_length=?,downloaded_at=?
WHERE chat_jid=? AND msg_id=?"""


ORIGINAL_DATE = """SELECT m.ZMESSAGEDATE FROM ZWAMESSAGE m JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
WHERE m.ZSTANZAID=? AND c.ZCONTACTJID IN (?,?) AND m.ZISFROMME=? AND m.ZMESSAGEDATE>0
AND c.ZHIDDEN=0 AND c.ZREMOVED=0 AND c.ZSESSIONTYPE IN (0,1)"""


def repair_edited_dates(archive, desktop, alternate):
    revised = 0
    for chat, mid, mine, stamp in archive.execute(
            "SELECT chat_jid,msg_id,from_me,ts FROM messages WHERE edited=1 AND deleted_at IS NULL"):
        dates = {int(value + 978307200) for value, in desktop.execute(
            ORIGINAL_DATE, (mid, chat, alternate.get(chat, chat), mine))}
        if len(dates) == 1 and (original := dates.pop()) < stamp:
            archive.execute("UPDATE messages SET ts=? WHERE chat_jid=? AND msg_id=? AND ts=?",
                            (original, chat, mid, stamp))
            archive.execute("""UPDATE chats SET last_message_ts=(
                SELECT max(ts) FROM messages WHERE chat_jid=? AND deleted_for_me=0)
                WHERE jid=? AND last_message_ts=?""", (chat, chat, stamp))
            revised += 1
    return revised


def seed_chats(archive, source, alternate):
    chats = {j for j, in archive.execute("SELECT jid FROM chats")}
    rows = source.execute("""SELECT ZCONTACTJID,ZPARTNERNAME,ZARCHIVED,ZUNREADCOUNT,ZLASTMESSAGEDATE
        FROM ZWACHATSESSION WHERE ZHIDDEN=0 AND ZREMOVED=0 AND ZSESSIONTYPE IN (0,1) ORDER BY ZLASTMESSAGEDATE DESC""")
    for jid, name, archived, unread, stamp in rows:
        if not JID.fullmatch(jid or "") or jid in chats or alternate.get(jid) in chats:
            continue
        target = alternate.get(jid, jid) if jid.endswith("@lid") else jid
        archive.execute("""INSERT INTO chats(jid,name,kind,archived,unread,unread_count,last_message_ts)
        VALUES(?,?,?,?,?,?,?)""",(target,name,"group" if jid.endswith("@g.us") else "dm",int(bool(archived)),
                                   int(bool(unread)),max(0,unread or 0),int(stamp+978307200) if stamp else 0))
        chats.add(target)


def stash(source, folder, key, expected):
    if not source.is_file() or source.stat().st_size > 100*1024*1024:
        return None
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    suffix = source.suffix if re.fullmatch(r"\.[A-Za-z0-9]{1,10}",source.suffix) else ""
    dest = folder / (hashlib.sha256(key.encode()).hexdigest() + suffix)
    digest = hashlib.sha256()
    temp = None
    try:
        with source.open("rb") as stream, tempfile.NamedTemporaryFile(dir=folder, delete=False) as output:
            temp = pathlib.Path(output.name)
            for block in iter(lambda: stream.read(1024*1024), b""):
                digest.update(block)
                output.write(block)
            size = output.tell()
        if not size or (expected and digest.digest() != expected):
            return None
        temp.replace(dest)
        return str(dest),digest.digest(),size,int(time.time())
    finally:
        if temp:
            temp.unlink(missing_ok=True)


def update_detail(archive,chat,mid,kind,vcard,card_name,lat,lon):
    if kind==4 and (vcard or "").startswith("BEGIN:VCARD"):
        label = card_name or "Shared contact"
        buttons = json.dumps([{"type":"contact_card","display_text":card_name or "","id":vcard}])
        archive.execute("UPDATE messages SET text=?,display_text=?,buttons=?,banana_payload_kind=NULL WHERE chat_jid=? AND msg_id=?",
                        (label,label,buttons,chat,mid))
    elif kind==5 and lat is not None and lon is not None and -90<=lat<=90 and -180<=lon<=180:
        archive.execute("INSERT OR IGNORE INTO message_locations(chat_jid,msg_id,latitude,longitude) VALUES(?,?,?,?)",(chat,mid,lat,lon))
        archive.execute("UPDATE messages SET media_type='location',banana_payload_kind=NULL WHERE chat_jid=? AND msg_id=?",(chat,mid))
    elif kind in (28,59):
        label="protocolMessage:EPHEMERAL_SETTING" if kind==28 else "desktopCall"
        archive.execute("UPDATE messages SET banana_payload_kind=? WHERE chat_jid=? AND msg_id=? AND banana_payload_kind IS NOT ?",
                        (label,chat,mid,label))
    else:
        return False
    return True


def import_attachments(archive, source, history, owner, alternate, root, store, counts):
    chats = dict(archive.execute("SELECT jid,name FROM chats WHERE kind IN ('dm','group')"))
    media = (root/"Message/Media").resolve()
    for jid,mid,mine,stamp,member,push,kind,event,path,caption,vcard,card_name,lat,lon in source.execute(NATIVE_ROWS):
        keys = [k for k in (jid,alternate.get(jid)) if k]
        targets = [k for k in keys if k in chats]
        if len(targets)!=1:
            counts["unmapped_or_ambiguous"]+=1
            continue
        target = targets[0]
        if any(archive.execute(PURGED,(k,mid)).fetchone() or
               (history and history.execute(RESTRICTED,(k,mid)).fetchone()) for k in keys):
            continue
        existing = [(k,r) for k in keys if (r := archive.execute(EXISTING_MEDIA,(k,mid)).fetchone())]
        mt = MEDIA.get(kind,"")
        if existing and len(existing)==1 and (existing[0][1][-1] or "").startswith("desktop") and kind in (4,5,28,59):
            target,details=existing[0]
            if not any(details[3:6]):
                if update_detail(archive,target,mid,kind,vcard,card_name,lat,lon):
                    counts["enriched"]+=1
            continue
        if existing:
            if len(existing)!=1:
                continue
            target, (old_type,local,expected,deleted,revoked,purged,payload) = existing[0]
            if old_type!=mt or not mt or local or deleted or revoked or purged or payload=="viewOnce":
                continue
        else:
            expected = None
            sender = owner if mine else member if jid.endswith("@g.us") else target
            if sender and not JID.fullmatch(sender):
                sender = None
            label = EVENTS.get((kind,event), {6:"stub:GROUP_UPDATE",10:"desktopNotice",12:"stub:CIPHERTEXT",
                               75:"messageHistoryNotice",46:"desktopPoll",66:"desktopAlbum",
                               5:"desktopLocation",4:"desktopContact"}.get(kind,"desktopUnavailable"))
            text = vcard if kind==4 and (vcard or "").startswith("BEGIN:VCARD") else ""
            stamp = int(stamp+978307200)
            archive.execute("""INSERT INTO messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,content_ts,from_me,
                text,display_text,media_type,media_caption,filename,mime_type,banana_payload_kind,revoked)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""", (target,chats[target],mid,sender,push,stamp,stamp,mine,
                text,text,mt,caption if mt else None,caption if kind==8 else None,
                mimetypes.guess_type(path or "")[0] if mt else None,None if mt else label,int(kind==14)))
            update_detail(archive,target,mid,kind,vcard,card_name,lat,lon)
            counts["additional_records"]+=1
        if mt and path and store:
            file = (root/"Message"/path).resolve()
            if media in file.parents:
                saved = stash(file,store/"media/desktop",target+"|"+mid,expected)
                if saved:
                    archive.execute(SAVE_MEDIA,(*saved,target,mid))
                    counts["cached_media"]+=1


def seed_portraits(source, root, store, alternate):
    folder=store/"portraits"
    folder.mkdir(mode=0o700,exist_ok=True)
    allowed=(root/"Media/Profile").resolve()
    count=0
    for jid,path in source.execute("SELECT ZJID,ZPATH FROM ZWAPROFILEPICTUREITEM WHERE length(ZPATH)>0"):
        if not JID.fullmatch(jid or ""):continue
        for ext in (".thumb",".jpg"):
            src=(root/(path+ext)).resolve()
            if src.parent!=allowed or not src.is_file() or src.stat().st_size>8*1024*1024:continue
            for key in {jid,alternate.get(jid,jid)}:
                dest=folder/(hashlib.sha256(key.encode()).hexdigest()+(".thumb" if ext==".thumb" else ".full"))
                with tempfile.NamedTemporaryFile(dir=folder,delete=False) as f:
                    f.write(src.read_bytes())
                os.replace(f.name,dest)
            count+=1
    return count


def ingest(store, desktop, apply, backup, automatic=False):
    with (store / "LOCK").open("r") as lock, contextlib.ExitStack() as stack:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        connect = lambda path, mode: stack.enter_context(database(path, mode))
        session = connect(store / "session.db", "rw")
        session.execute("PRAGMA query_only=ON")
        owners = list(session.execute("SELECT jid FROM whatsmeow_device"))
        native = plistlib.loads((desktop / "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist").read_bytes()).get("OwnJabberID")
        if len(owners) != 1 or not native or re.sub(r":\d+(?=@)", "", owners[0][0]) != native:
            raise ValueError("Desktop and connector account identities must match")
        pairs = [(p + "@s.whatsapp.net", l + "@lid") for l, p in session.execute("SELECT lid,pn FROM whatsmeow_lid_map")]
        archive = connect(store / "wacli.db", "rw")
        archive.execute("PRAGMA foreign_keys=ON")
        marker=store/"banana-desktop-import-v4.json"
        if automatic and marker.exists() and time.time()-marker.stat().st_mtime < 86400:
            return {"already_checked":1}
        if apply and not (automatic and backup.is_file()):
            if not backup:
                raise ValueError("Supply a new backup path")
            fd = os.open(backup, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            os.close(fd)
            try:
                archive.backup(connect(backup, "rw"))
            except BaseException:
                backup.unlink(missing_ok=True)
                raise
        source = connect(desktop / "ChatStorage.sqlite", "ro")
        path = store / "banana-history.sqlite"
        history = connect(path, "ro") if path.exists() else None
        archive.execute("BEGIN IMMEDIATE")
        alternate = dict(pairs + [(b,a) for a,b in pairs])
        seed_chats(archive,source,alternate)
        counts = import_rows(archive, source, history, native, pairs)
        counts["edited_dates"] = repair_edited_dates(archive, source, alternate)
        import_attachments(archive,source,history,native,alternate,desktop,store if apply else None,counts)
        if archive.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError("Archive integrity check failed")
        if apply:
            archive.commit()
            counts["portraits"]=seed_portraits(source,desktop,store,alternate)
            if automatic:
                pending=marker.with_suffix(".tmp")
                pending.write_text(json.dumps(counts))
                pending.replace(marker)
        else:
            archive.rollback()
        return dict(counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--store", required=True, type=pathlib.Path)
    parser.add_argument("--desktop", type=pathlib.Path, default=pathlib.Path.home()/"Library/Group Containers/group.net.whatsapp.WhatsApp.shared")
    parser.add_argument("--automatic",action="store_true")
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--backup", type=pathlib.Path)
    args = parser.parse_args()
    if args.automatic:
        actual=pathlib.Path(os.environ.get("BANANA_ARCHIVE_PATH",str(args.store)))
        if actual.samefile(args.store):
            args.store=actual
        if os.environ.get("BANANA_DESKTOP_PATH"):
            args.desktop=pathlib.Path(os.environ["BANANA_DESKTOP_PATH"])
        try:
            (args.desktop/"ChatStorage.sqlite").stat()
            ingest(args.store,args.desktop,True,args.store/"pre-automatic-desktop.sqlite",True)
            print(json.dumps({"event":"desktop_history_ready"}),file=sys.stderr)
            (args.store/"banana-desktop-status.json").unlink(missing_ok=True)
        except FileNotFoundError:
            pass
        except Exception as failure:
            import traceback
            trace=traceback.extract_tb(failure.__traceback__)
            frame=next((f for f in reversed(trace) if f.filename==__file__),trace[-1])
            status={"result":type(failure).__name__,"at":frame.name,"line":frame.lineno}
            (args.store/"banana-desktop-status.json").write_text(json.dumps(status))
            if isinstance(failure,PermissionError):
                print(json.dumps({"event":"desktop_history_permission"}),file=sys.stderr)
            raise
    else:
        print(ingest(args.store, args.desktop, args.apply, args.backup))
