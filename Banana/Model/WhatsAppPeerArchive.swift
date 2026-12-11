#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED && BANANA_AI
import Foundation
import GRDB

struct WhatsAppPeerArchive {
    struct Identity: Codable, Equatable {
        let owner: String
        let store: String
    }

    struct Page: Codable {
        let source: Identity
        let end: Int64
        let more: Bool
        var records: [Record]
    }

    struct Exchange: Codable {
        let receiver: Identity
        let after: Int64
        let upload: Page
    }

    struct Record: Codable {
        let chat: String
        let id: String
        let kind: String
        let name: String
        let archived: Bool
        let time: Int64
        let mine: Bool
        let fields: [String?]
        let media: [Data?]
    }

    enum Failure: LocalizedError {
        case unavailable, wrongAccount, invalidPage
        var errorDescription: String? {
            switch self {
            case .unavailable: "Link WhatsApp on both devices."
            case .wrongAccount: "The linked WhatsApp accounts or archives do not match."
            case .invalidPage: "The history page could not be read."
            }
        }
    }
    let directory: URL
    static let text = ["sender_jid", "sender_name", "text", "display_text", "quoted_msg_id", "quoted_sender_jid", "reaction_to_id", "reaction_emoji", "media_type", "media_caption", "filename", "mime_type", "direct_path", "file_length", "banana_payload_kind", "edited", "edited_ts", "content_ts", "is_forwarded", "forwarding_score"]
    static let blobs = ["media_key", "file_sha256", "file_enc_sha256"]
    static let columns = text + blobs
    static let scan = """
        SELECT m.rowid AS position,m.chat_jid,m.msg_id,c.kind,c.name,c.archived,m.ts,m.from_me,
        \((text.map { "CAST(m." + $0 + " AS TEXT) AS " + $0 } + blobs.map { "m." + $0 }).joined(separator: ",")),m.revoked,m.deleted_for_me,m.deleted_at,m.payload_purged_at
        FROM messages m JOIN chats c ON c.jid=m.chat_jid WHERE m.rowid>? ORDER BY m.rowid LIMIT 25
        """
    static let insert = """
        INSERT INTO messages(chat_jid,msg_id,ts,from_me,\(columns.joined(separator: ",")))
        VALUES(\(Array(repeating: "?", count: columns.count + 4).joined(separator: ",")))
        ON CONFLICT(chat_jid,msg_id) DO NOTHING
        """
    static let chatSQL = "INSERT INTO chats(jid,kind,name,archived,last_message_ts) VALUES(?,?,?,?,?) ON CONFLICT(jid) DO NOTHING"
    static let purgeSQL = "SELECT 1 FROM message_payload_purges WHERE chat_jid=? AND msg_id=?"
    static let touchSQL = "UPDATE chats SET last_message_ts=? WHERE jid=? AND COALESCE(last_message_ts,0)<?"
    static let identitySQL = "SELECT store_id FROM retrieval_state WHERE id=1"
    static let ownerSQL = "SELECT jid FROM whatsmeow_device LIMIT 2"

    private func database(_ name: String, writable: Bool = false) throws -> DatabaseQueue {
        let file = directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.unavailable }
        var config = Configuration()
        config.readonly = !writable
        config.busyMode = .timeout(1)
        return try DatabaseQueue(path: file.path, configuration: config)
    }

    func identity() throws -> Identity {
        let ids = try database("session.db").read { try String.fetchAll($0, sql: Self.ownerSQL) }
        guard ids.count == 1, let jid = ids.first else { throw Failure.unavailable }
        let owner = WhatsAppNames.userIdentity(jid)
        guard owner.hasSuffix("@s.whatsapp.net"), let store = try database("wacli.db").read({ try String.fetchOne($0, sql: Self.identitySQL) }) else { throw Failure.unavailable }
        return Identity(owner: owner, store: store)
    }

    static let restrictedSQL = "SELECT 1 FROM history_classification WHERE chat=? AND id=? AND source='restriction'"

    private func transferable(_ records: [Record]) throws -> [Record] {
        let visible = records.filter { $0.fields.count == Self.text.count && $0.fields[Self.text.firstIndex(of: "banana_payload_kind")!] != "viewOnce" }
        guard !visible.isEmpty, FileManager.default.fileExists(atPath: directory.appending(path: "banana-history.sqlite").path) else { return visible }
        return try database("banana-history.sqlite").read { db in
            try visible.filter { try Int.fetchOne(db, sql: Self.restrictedSQL, arguments: [$0.chat,$0.id]) == nil }
        }
    }

    func page(after cursor: Int64, expected: Identity) throws -> Page {
        guard try identity() == expected, cursor >= 0 else { throw Failure.wrongAccount }
        return try database("wacli.db").read { db in
            let rows = try Row.fetchAll(db, sql: Self.scan, arguments: [cursor])
            var result = Page(source: expected, end: cursor, more: false, records: [])
            var end = cursor
            var size = 0
            for row in rows.prefix(24) {
                let position: Int64 = row["position"]
                let hidden: Bool = row["revoked"] || row["deleted_for_me"]
                let type: String? = row["banana_payload_kind"]
                if hidden || (row["deleted_at"] as Int64?) != nil || (row["payload_purged_at"] as Int64?) != nil || type == "viewOnce" {
                    end = position
                    continue
                }
                let record = Record(chat: row["chat_jid"], id: row["msg_id"], kind: row["kind"], name: row["name"] ?? "", archived: row["archived"], time: row["ts"], mine: row["from_me"], fields: Self.text.map { row[$0] as String? }, media: Self.blobs.map { row[$0] as Data? })
                let bytes = try JSONEncoder().encode(record).count
                if size + bytes > 512_000 && !result.records.isEmpty { break }
                guard bytes < 900_000 else { throw Failure.invalidPage }
                end = position
                size += bytes
                result.records.append(record)
            }
            return Page(source: expected, end: end, more: rows.last.map { ($0["position"] as Int64) > end } ?? false, records: try transferable(result.records))
        }
    }

    func merge(_ page: Page, into expected: Identity) throws {
        guard try identity() == expected, page.source.owner == expected.owner else { throw Failure.wrongAccount }
        guard page.records.count <= 24, page.end >= 0 else { throw Failure.invalidPage }
        let records = try transferable(page.records)
        if records.isEmpty { return }
        try database("wacli.db", writable: true).write { db in
            for row in records {
                guard row.fields.count == Self.text.count, row.media.count == Self.blobs.count, !row.chat.isEmpty, !row.id.isEmpty else { throw Failure.invalidPage }
                if try Int.fetchOne(db, sql: Self.purgeSQL, arguments: [row.chat,row.id]) != nil { continue }
                try db.execute(sql: Self.chatSQL, arguments: [row.chat,row.kind,row.name,row.archived,row.time])
                var args: StatementArguments = [row.chat,row.id,row.time,row.mine]
                args += StatementArguments(row.fields)
                args += StatementArguments(row.media)
                try db.execute(sql: Self.insert, arguments: args)
                if db.changesCount > 0 {
                    try db.execute(sql: Self.touchSQL, arguments: [row.time,row.chat,row.time])
                }
            }
        }
    }
}
#endif
