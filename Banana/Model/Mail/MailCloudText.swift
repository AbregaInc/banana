#if !BANANA_PUBLIC
import Foundation
import GRDB

enum MailCloudText {
    struct Part: Codable, Equatable, Sendable {
        var partId: String
        var name: String
        var text: String
    }

    static let charactersMost = 200_000

    private static let nameEnd: Character = "\u{1F}", partEnd: Character = "\u{1E}"

    static func indexed(_ parts: [Part]) -> String {
        let clean = { (text: String) in text.filter { $0 != nameEnd && $0 != partEnd } }
        return String(parts.map { clean($0.name) + String(nameEnd) + clean($0.text) }
            .joined(separator: String(partEnd)).prefix(charactersMost))
    }

    static func excerpt(_ stored: String, words: [String], before: Int = 18, after: Int = 110) -> String? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        for part in stored.split(separator: partEnd, omittingEmptySubsequences: true) {
            let fields = part.split(separator: nameEnd, maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { continue }
            let name = String(fields[0]), text = fields[1]
            let found = words.compactMap { text.range(of: $0, options: options) }.min { $0.lowerBound < $1.lowerBound }
            guard let found else { continue }
            var start = text.index(found.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
            if start > text.startIndex, let space = text[start..<found.lowerBound].firstIndex(where: \.isWhitespace) {
                start = text.index(after: space)
            }
            var end = text.index(found.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex, let space = text[found.upperBound..<end].lastIndex(where: \.isWhitespace) { end = space }
            let shown = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (start > text.startIndex ? "…" : "") + shown + (end < text.endIndex ? "…" : "") + " · " + name
        }
        return nil
    }

    static func register(in migrations: inout MailMigrations) {
        migrations.index.registerMigration("v16-cloud-text") { db in
            try db.execute(sql: "ALTER TABLE message ADD COLUMN cloud_text INTEGER NOT NULL DEFAULT 0")
            try db.execute(sql: """
                CREATE INDEX message_cloud_text ON message(account_pk, internal_date DESC, msg_pk DESC)
                WHERE cloud_text = 1 AND vis != 4
                """)
        }
        migrations.blobs.registerMigration("mail-cloud-attachment-text-v1") { db in
            try db.execute(sql: """
                CREATE TABLE attachment_text(account TEXT NOT NULL, gmail_id TEXT NOT NULL, text BLOB NOT NULL,
                    PRIMARY KEY(account, gmail_id)) WITHOUT ROWID
                """)
            for (event, ref) in [("INSERT", "new"), ("DELETE", "old"), ("UPDATE OF text", "new")] {
                try db.execute(sql: """
                    CREATE TRIGGER ranked_attachment_text_\(event.prefix(3)) AFTER \(event) ON attachment_text BEGIN
                    INSERT INTO ranked_blob_dirty VALUES(\(ref).account,\(ref).gmail_id,randomblob(16))
                        ON CONFLICT(account,gmail_id) DO UPDATE SET version=excluded.version; END
                    """)
            }
        }
        migrations.blobs.registerMigration("mail-cloud-attachment-text-v2") { db in
            try db.execute(sql: """
                DROP TRIGGER IF EXISTS ranked_attachment_text_UPD;
                CREATE TRIGGER ranked_attachment_text_UPD AFTER UPDATE OF text ON attachment_text
                WHEN old.text IS NOT new.text BEGIN
                INSERT INTO ranked_blob_dirty VALUES(new.account,new.gmail_id,randomblob(16))
                    ON CONFLICT(account,gmail_id) DO UPDATE SET version=excluded.version; END
                """)
        }
    }

    static func store(_ items: [(account: String, gmailID: String, parts: [Part])], in db: Database) throws {
        let statement = try db.cachedStatement(sql: """
            INSERT INTO attachment_text(account,gmail_id,text) VALUES(?,?,?)
            ON CONFLICT(account,gmail_id) DO UPDATE SET text=excluded.text
            """)
        for item in items {
            let text = indexed(item.parts)
            guard !text.isEmpty else { continue }
            try statement.execute(arguments: [item.account.lowercased(), item.gmailID, try MailBlobCodec.encode(Data(text.utf8))])
        }
    }

    static func text(account: String, gmailID: String, in db: Database) throws -> String {
        guard let blob = try Data.fetchOne(db, sql: "SELECT text FROM attachment_text WHERE account=? AND gmail_id=?",
                                           arguments: [account.lowercased(), gmailID]) else { return "" }
        return String(decoding: try MailBlobCodec.decode(blob), as: UTF8.self)
    }
}
#endif
