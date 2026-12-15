import Foundation
import GRDB

@main struct ArchiveCheck {
    typealias Archive = WhatsAppPeerArchive

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ name: String, _ jid: String) throws -> Archive {
            let directory = root.appending(path: name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try DatabaseQueue(path: directory.appending(path: "session.db").path).write {
                try $0.execute(sql: "CREATE TABLE whatsmeow_device(jid TEXT PRIMARY KEY,identity_key TEXT); INSERT INTO whatsmeow_device VALUES(?,'secret')", arguments: [jid])
            }
            try DatabaseQueue(path: directory.appending(path: "wacli.db").path).write { db in
                try db.execute(sql: "CREATE TABLE retrieval_state(id INTEGER PRIMARY KEY,store_id TEXT); INSERT INTO retrieval_state VALUES(1,?)", arguments: [name])
                try db.execute(sql: "CREATE TABLE chats(jid TEXT PRIMARY KEY,kind TEXT,name TEXT,archived INTEGER,last_message_ts INTEGER)")
                try db.execute(sql: "CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id))")
                try db.execute(sql: """
                    CREATE TABLE messages(rowid INTEGER PRIMARY KEY AUTOINCREMENT,chat_jid TEXT,msg_id TEXT,ts INTEGER,from_me INTEGER,
                    \(Archive.columns.joined(separator: ",")),revoked INTEGER DEFAULT 0,deleted_for_me INTEGER DEFAULT 0,deleted_at INTEGER,payload_purged_at INTEGER,UNIQUE(chat_jid,msg_id))
                    """)
            }
            return Archive(directory: directory)
        }
        let a = try make("desktop", "1:2@s.whatsapp.net")
        let b = try make("phone", "1:3@s.whatsapp.net")
        let other = try make("other", "2:4@s.whatsapp.net")
        let owner = try a.identity()
        let receiver = try b.identity()
        precondition(owner.owner == receiver.owner && owner.store != receiver.store)
        try DatabaseQueue(path: a.directory.appending(path: "banana-history.sqlite").path).write { db in
            try db.execute(sql: "CREATE TABLE history_classification(chat TEXT,id TEXT,source TEXT,kind TEXT,PRIMARY KEY(chat,id,source)); INSERT INTO history_classification VALUES('1@g.us','5','restriction','hidden')")
            let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + Archive.restrictedSQL, arguments: ["1@g.us","5"])
            precondition(plan.contains { ($0["detail"] as String).contains("INDEX") })
        }
        let source = try DatabaseQueue(path: a.directory.appending(path: "wacli.db").path)
        try source.write { db in
            try db.execute(sql: Archive.chatSQL, arguments: ["1@g.us","group","Group",false,10])
            for i in 1...37 {
                try db.execute(sql: "INSERT INTO messages(chat_jid,msg_id,ts,from_me,text,revoked,banana_payload_kind) VALUES('1@g.us',?,?,0,?,?,?)",
                               arguments: [String(i),i,"Example",i==4,i==3 ? "viewOnce" : ""])
            }
            for (sql,args,expected): (String,StatementArguments,String) in [
                (Archive.scan,[0],"INTEGER PRIMARY KEY"),(Archive.touchSQL,[100,"1@g.us",100],"INDEX"),
                (Archive.purgeSQL,["1@g.us","1"],"INDEX"),(Archive.identitySQL,[],"INTEGER PRIMARY KEY")] {
                let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: args)
                precondition(plan.contains { ($0["detail"] as String).contains(expected) })
            }
        }
        let dest = try DatabaseQueue(path: b.directory.appending(path: "wacli.db").path)
        try dest.write { db in
            try db.execute(sql: "INSERT INTO message_payload_purges VALUES('1@g.us','2')")
        }
        var cursor: Int64 = 0
        repeat {
            let page = try a.page(after: cursor, expected: owner)
            do { try other.merge(page, into: other.identity()); preconditionFailure("cross-account merge") }
            catch Archive.Failure.wrongAccount {}
            try b.merge(page, into: receiver)
            try b.merge(page, into: receiver)
            cursor = page.end
            if !page.more { break }
        } while true
        let count = try dest.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM messages") }
        precondition(count == 33 && cursor == 37)
        print("Account matching, indexed paging, restrictions, purges and replay passed")
    }
}
