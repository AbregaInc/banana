from pathlib import Path
import runpy
import sqlite3
import unittest

module = runpy.run_path(str(Path(__file__).with_name("import-desktop-text.py")))


class HistoryImportTests(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()
