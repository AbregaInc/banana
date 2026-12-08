from pathlib import Path
import runpy
import sqlite3
import unittest
import tempfile
import hashlib

module = runpy.run_path(str(Path(__file__).with_name("import-desktop-text.py")))


class HistoryImportTests(unittest.TestCase):
    def test_desktop_can_supply_original_date_without_replacing_edited_text(self):
        archive = sqlite3.connect(":memory:")
        desktop = sqlite3.connect(":memory:")
        archive.executescript("""
            CREATE TABLE messages(chat_jid,msg_id,from_me,ts,edited,deleted_at,text,PRIMARY KEY(chat_jid,msg_id));
            INSERT INTO messages VALUES('1@lid','first',0,978307500,1,NULL,'Edited');
            INSERT INTO messages VALUES('1@lid','second',0,978307400,0,NULL,'Next');
        """)
        desktop.executescript("""
            CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID,ZHIDDEN,ZREMOVED,ZSESSIONTYPE);
            CREATE TABLE ZWAMESSAGE(ZSTANZAID,ZCHATSESSION,ZISFROMME,ZMESSAGEDATE);
            CREATE INDEX by_id ON ZWAMESSAGE(ZSTANZAID);
            INSERT INTO ZWACHATSESSION VALUES(1,'2@s.whatsapp.net',0,0,0);
            INSERT INTO ZWAMESSAGE VALUES('first',1,0,100);
        """)
        archive.executescript("CREATE TABLE chats(jid PRIMARY KEY,last_message_ts); INSERT INTO chats VALUES('1@lid',978307500); ALTER TABLE messages ADD COLUMN deleted_for_me DEFAULT 0")
        plan = desktop.execute("EXPLAIN QUERY PLAN " + module["ORIGINAL_DATE"], ("first","1@lid","2@s.whatsapp.net",0)).fetchall()
        self.assertIn("USING INDEX by_id", str(plan))
        self.assertEqual(module["repair_edited_dates"](archive, desktop, {}), 0)
        aliases = {"1@lid":"2@s.whatsapp.net"}
        self.assertEqual(module["repair_edited_dates"](archive, desktop, aliases), 1)
        self.assertEqual(module["repair_edited_dates"](archive, desktop, aliases), 0)
        self.assertEqual(archive.execute("SELECT last_message_ts FROM chats").fetchone(), (978307400,))
        self.assertEqual(list(archive.execute("SELECT text FROM messages ORDER BY ts")), [("Edited",), ("Next",)])

    def test_preserve_local_media_and_scope_portraits_to_verified_paths(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            (root/"Media/Profile").mkdir(parents=True)
            photo=root/"Media/Profile/photo.thumb"
            photo.write_bytes(b"picture")
            (root/"outside.thumb").write_bytes(b"private")
            db=sqlite3.connect(":memory:")
            db.executescript("""CREATE TABLE ZWAPROFILEPICTUREITEM(ZJID,ZPATH);
                 INSERT INTO ZWAPROFILEPICTUREITEM VALUES('1@lid','Media/Profile/photo'),('2@lid','outside');""")
            self.assertEqual(module["seed_portraits"](db,root,root,{"1@lid":"3@s.whatsapp.net"}),1)
            self.assertEqual(len(list((root/"portraits").iterdir())),2)
            self.assertIsNone(module["stash"](photo,root/"copies","one",b"different"))
            saved=module["stash"](photo,root/"copies","one",hashlib.sha256(b"picture").digest())
            self.assertEqual(Path(saved[0]).read_bytes(),b"picture")

    def test_import_preserves_identity_restrictions_and_existing_messages(self):
        archive = sqlite3.connect(":memory:")
        desktop = sqlite3.connect(":memory:")
        archive.executescript("""
        CREATE TABLE chats(jid PRIMARY KEY,name,kind);
        CREATE TABLE messages(chat_jid,chat_name,msg_id,sender_jid,sender_name,ts,content_ts,from_me,text,display_text,UNIQUE(chat_jid,msg_id));
        CREATE TABLE message_payload_purges(chat_jid,msg_id,PRIMARY KEY(chat_jid,msg_id));
        CREATE TABLE history_classification(chat,id,source,PRIMARY KEY(chat,id,source));
        INSERT INTO chats VALUES ('1@s.whatsapp.net','Noor','dm');
        INSERT INTO message_payload_purges VALUES ('3@lid','removed');
        INSERT INTO history_classification VALUES ('1@s.whatsapp.net','secret','restriction');
        """)
        desktop.executescript("""
        CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID,ZHIDDEN,ZREMOVED,ZSESSIONTYPE);
        CREATE TABLE ZWAGROUPMEMBER(Z_PK INTEGER PRIMARY KEY,ZCHATSESSION,ZMEMBERJID);
        CREATE TABLE ZWAMESSAGE(Z_PK INTEGER PRIMARY KEY,ZCHATSESSION,ZGROUPMEMBER,ZSTANZAID,ZISFROMME,ZMESSAGEDATE,ZTEXT,ZPUSHNAME,ZMESSAGETYPE);
        INSERT INTO ZWACHATSESSION VALUES(1,'3@lid',0,0,0),(2,'1@s.whatsapp.net',1,0,0);
        INSERT INTO ZWAMESSAGE VALUES(1,1,NULL,'old',0,1,'Searchable','Noor',0),
          (2,1,NULL,'removed',0,1,'Deleted','',0),(3,1,NULL,'secret',0,1,'Hidden','',0),
          (4,1,NULL,'media',0,1,'Once','',1),(5,2,NULL,'private',0,1,'Private','',0);
        """)
        def load():
            return module["import_rows"](archive, desktop, archive, "2@s.whatsapp.net", [("1@s.whatsapp.net","3@lid")])
        self.assertEqual(load()["added"], 1)
        self.assertEqual(load()["added"], 0)
        self.assertEqual(archive.execute("SELECT chat_jid,sender_jid,text FROM messages").fetchone(),
                         ("1@s.whatsapp.net","1@s.whatsapp.net","Searchable"))
        for name in ["EXISTING","RESTRICTED","PURGED"]:
            plan = archive.execute("EXPLAIN QUERY PLAN " + module[name], ("chat","message")).fetchall()
            self.assertIn("INDEX", str(plan))
        plan = desktop.execute("EXPLAIN QUERY PLAN " + module["HISTORY"]).fetchall()
        self.assertEqual(sum("SCAN" in step[-1] for step in plan), 1)
        desktop.executescript("ALTER TABLE ZWAMESSAGE ADD COLUMN ZGROUPEVENTTYPE; ALTER TABLE ZWAMESSAGE ADD COLUMN ZMEDIAITEM; CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH,ZTITLE,ZVCARDSTRING,ZVCARDNAME,ZLATITUDE,ZLONGITUDE)")
        plan=desktop.execute("EXPLAIN QUERY PLAN "+module["NATIVE_ROWS"]).fetchall()
        self.assertEqual(sum("SCAN" in step[-1] for step in plan),1)


if __name__ == "__main__":
    unittest.main()
