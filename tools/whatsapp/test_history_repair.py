import importlib.util
from pathlib import Path
import plistlib
import sqlite3
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("repair", Path(__file__).with_name("repair-history.py"))
repair = importlib.util.module_from_spec(spec)
spec.loader.exec_module(repair)


class HistoryRepairTests(unittest.TestCase):
    def test_history_notice_requires_verified_shape(self):
        self.assertEqual(repair.classify((75,2,None,None), Path(".")), "historyNotice")
        for row in [(75,0,None,None), (75,2,10,None), (75,2,None,"Media/item")]:
            self.assertIsNone(repair.classify(row,Path(".")))

    def test_history_windows_span_pages_and_isolate_chats(self):
        def row(chat, mid, **fields):
            return dict(ChatJID=chat, MsgID=mid, **fields)
        pages = [[row("a","first",Text="content"), row("b","first"),row("a","second")],
                 [row("a","third"), row("a","fourth",PayloadKind="stub:GROUP_CREATE"),
                  row("b","second"), row("a","fifth"),row("b","third",Text="content")]]
        self.assertEqual(list(repair.history_windows(pages, {("b","second")}, 2)),
                         [("a","first"), ("a","fourth")])
        for kind in ["", "empty", "messageContextInfo"]:
            blank = [[row("a","first",Text="content"), row("a","second",PayloadKind=kind)]]
            self.assertEqual(list(repair.history_windows(blank, {}, 2)), [("a","first")])

    def test_account_chat_identity_types_and_replay(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            prefs = root / "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist"
            prefs.parent.mkdir(parents=True)
            prefs.write_bytes(plistlib.dumps({"OwnJabberID": "1@s.whatsapp.net"}))
            db = sqlite3.connect(root / "ChatStorage.sqlite")
            db.executescript("""
                CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
                CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZGROUPEVENTTYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
                CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
                CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT);
                INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us'),(2,'2@g.us');
                INSERT INTO ZWAMEDIAITEM VALUES (1,'Media/picture.jpg'),(2,'Media/missing.jpg'),(3,'../outside.jpg');
                INSERT INTO ZWAMESSAGE VALUES (1,'message',0,0,'Hello',NULL),(1,'group',6,2,NULL,NULL),
                  (1,'deleted',14,0,'Old content',1),(1,'unknown',75,0,'Secret',1),(2,'other',0,0,'Other chat',NULL),
                  (1,'image',1,0,NULL,1),(1,'missing',1,0,NULL,2),(1,'escaped',1,0,NULL,3),
                  (1,'ambiguous',0,0,'First',NULL),(1,'ambiguous',0,0,'Second',NULL);
            """)
            (root / "Message/Media").mkdir(parents=True)
            (root / "Message/Media/picture.jpg").touch()
            (root / "outside.jpg").touch()
            plans = [r[-1] for r in db.execute("EXPLAIN QUERY PLAN " + repair.LOOKUP, ("message", "1@g.us"))]
            self.assertTrue(any("USING INDEX stanza" in p for p in plans), plans)
            db.close()
            ids = ["group","deleted","message","unknown","other","image","missing","escaped","ambiguous"]
            rows = [{"MsgID": i, "ChatJID":"1@g.us", "DisplayText":"(message)"} for i in ids]
            rows.append(dict(rows[0], MsgID="revoked", Revoked=True))
            run = lambda owner: repair.repair(root, root, owner, [rows, rows], True)
            with self.assertRaises(ValueError):
                run("9@s.whatsapp.net")
            for _ in range(2):
                self.assertEqual(run("1@s.whatsapp.net"), dict(placeholders=9, group=1, deleted=1, desktopText=1,
                                                              desktopPhoto=1, unknown=5))
            with sqlite3.connect(root / "ChatStorage.sqlite") as source:
                source.execute("UPDATE ZWACHATSESSION SET ZCONTACTJID='2@lid' WHERE Z_PK=2")
                source.execute("INSERT INTO ZWAMESSAGE VALUES(2,'removed',14,0,NULL,NULL)")
            direct = [dict(rows[0], ChatJID="2@s.whatsapp.net", MsgID=i) for i in ["removed","other"]]
            def resolve(*command):
                self.assertEqual(command, ("contacts","resolve","2@s.whatsapp.net"))
                return [dict(resolved=True, jid="2@s.whatsapp.net", lid="2@lid")]
            report = repair.repair(root, root, "1@s.whatsapp.net", [direct], False, read=resolve)
            self.assertEqual(report, dict(placeholders=2, deleted=1, unknown=1))
            output = sqlite3.connect(root / "banana-history.sqlite")
            self.assertEqual(output.execute("select count(*) from history_classification").fetchone()[0], 4)
            plan = output.execute("EXPLAIN QUERY PLAN SELECT source,kind FROM history_classification WHERE chat=? AND id=?",
                                  ("1@g.us","message")).fetchone()[-1]
            self.assertIn("USING PRIMARY KEY",plan)
            output.close()
            log = root / "Logs/WhatsApp_1/events.log"
            log.parent.mkdir(parents=True)
            log.write_text("message/edits/apply/edit/tooriginal/didApply/true\n"
                           "message/edits/apply/failed/tooriginal/didApply/false\n"
                           "message/edits/apply/foreign/tooriginal/didApply/true\n")
            with sqlite3.connect(root / "ChatStorage.sqlite") as db:
                db.execute("ALTER TABLE ZWAMESSAGE ADD COLUMN ZISFROMME INTEGER DEFAULT 0")
                db.execute("INSERT INTO ZWAMESSAGE VALUES(1,'original',7,0,'Revised',NULL,0)")
                plans = db.execute("EXPLAIN QUERY PLAN " + repair.EDIT_TARGET, ("original","1@g.us")).fetchall()
                self.assertTrue(any("USING INDEX stanza" in r[-1] for r in plans))
            source = dict(rows[0], SenderJID="3@lid", FromMe=False)
            events = [dict(source, MsgID=i) for i in ["edit","failed","foreign"]]
            events[-1]["SenderJID"] = "4@lid"
            original = dict(source, MsgID="original", FromMe=True, Edited=True, Text="Revised")
            for _ in range(2):
                report = repair.repair(root,root,"1@s.whatsapp.net",[events,[original]],True)
                self.assertEqual((report["appliedEdit"],report["unknown"]), (1,2))
                log.unlink(missing_ok=True)
            with sqlite3.connect(root / "banana-history.sqlite") as db:
                plan = db.execute("EXPLAIN QUERY PLAN " + repair.SAVED_EDIT, ("1@g.us","edit")).fetchone()[-1]
                self.assertIn("USING PRIMARY KEY",plan)


if __name__ == "__main__":
    unittest.main()
