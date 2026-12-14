#if (BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED && BANANA_AI) || BANANA_WHATSAPP_ARCHIVE_TESTS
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

    struct Position: Codable, Equatable {
        let time: Int64
        let row: Int64
    }

    struct Request: Codable, Equatable {
        enum Step: String, Codable { case head, walk, tail }
        static let operation = "whatsapp.archive.page.v1"
        let owner: String
        let store: String?
        let step: Step
        let walk: Position?
        let tail: Int64?
    }

    struct Slice: Codable {
        let source: Identity
        var records: [Record]
        let walk: Position?
        let tail: Int64?
        let more: Bool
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
    var receiver: String? = nil
    static let text = ["sender_jid", "sender_name", "text", "display_text", "quoted_msg_id", "quoted_sender_jid", "reaction_to_id", "reaction_emoji", "media_type", "media_caption", "filename", "mime_type", "direct_path", "file_length", "banana_payload_kind", "edited", "edited_ts", "content_ts", "is_forwarded", "forwarding_score"]
    static let blobs = ["media_key", "file_sha256", "file_enc_sha256"]
    static let columns = text + blobs
    static let selection = """
        SELECT m.rowid AS position,m.chat_jid,m.msg_id,c.kind,c.name,c.archived,m.ts,m.from_me,
        \((text.map { "CAST(m." + $0 + " AS TEXT) AS " + $0 } + blobs.map { "m." + $0 }).joined(separator: ",")),m.revoked,m.deleted_for_me,m.deleted_at,m.payload_purged_at
        FROM messages m JOIN chats c ON c.jid=m.chat_jid
        """
    static let scan = selection + " WHERE m.rowid>? ORDER BY m.rowid LIMIT 25"
    static let headSQL = selection + " ORDER BY m.ts DESC,m.rowid DESC LIMIT 25"
    static let walkSQL = selection + " WHERE (m.ts,m.rowid)<(?,?) ORDER BY m.ts DESC,m.rowid DESC LIMIT 25"
    static let topSQL = "SELECT MAX(rowid) FROM messages"
    static let anySQL = "SELECT 1 FROM messages LIMIT 1"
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
        let owner: String
        if let receiver {
            guard ids.isEmpty else { throw Failure.unavailable }
            owner = receiver
        } else {
            #if BANANA_FEATURE_WHATSAPP
            guard ids.count == 1, let jid = ids.first else { throw Failure.unavailable }
            owner = WhatsAppNames.userIdentity(jid)
            #else
            throw Failure.unavailable
            #endif
        }
        guard owner.hasSuffix("@s.whatsapp.net"), let store = try database("wacli.db").read({ try String.fetchOne($0, sql: Self.identitySQL) }) else { throw Failure.unavailable }
        return Identity(owner: owner, store: store)
    }

    func linkedDevices() throws -> Int {
        guard FileManager.default.fileExists(atPath: directory.appending(path: "session.db").path) else { return 0 }
        return try database("session.db").read { try String.fetchAll($0, sql: Self.ownerSQL) }.count
    }

    func holdsMessages() throws -> Bool {
        try database("wacli.db").read { try Int.fetchOne($0, sql: Self.anySQL) != nil }
    }

    static let restrictedSQL = "SELECT 1 FROM history_classification WHERE chat=? AND id=? AND source='restriction'"

    private func transferable(_ records: [Record]) throws -> [Record] {
        let visible = records.filter { $0.fields.count == Self.text.count && $0.fields[Self.text.firstIndex(of: "banana_payload_kind")!] != "viewOnce" }
        guard !visible.isEmpty, FileManager.default.fileExists(atPath: directory.appending(path: "banana-history.sqlite").path) else { return visible }
        return try database("banana-history.sqlite").read { db in
            try visible.filter { try Int.fetchOne(db, sql: Self.restrictedSQL, arguments: [$0.chat,$0.id]) == nil }
        }
    }

    private func gather(_ rows: [Row]) throws -> (records: [Record], taken: Int) {
        var records: [Record] = []
        var taken = 0
        var size = 0
        for row in rows.prefix(24) {
            let hidden: Bool = row["revoked"] || row["deleted_for_me"]
            let type: String? = row["banana_payload_kind"]
            if hidden || (row["deleted_at"] as Int64?) != nil || (row["payload_purged_at"] as Int64?) != nil || type == "viewOnce" {
                taken += 1
                continue
            }
            let record = Record(chat: row["chat_jid"], id: row["msg_id"], kind: row["kind"], name: row["name"] ?? "", archived: row["archived"], time: row["ts"], mine: row["from_me"], fields: Self.text.map { row[$0] as String? }, media: Self.blobs.map { row[$0] as Data? })
            let bytes = try JSONEncoder().encode(record).count
            if size + bytes > 512_000 && !records.isEmpty { break }
            guard bytes < 900_000 else { throw Failure.invalidPage }
            taken += 1
            size += bytes
            records.append(record)
        }
        return (records, taken)
    }

    func page(after cursor: Int64, expected: Identity) throws -> Page {
        guard try identity() == expected, cursor >= 0 else { throw Failure.wrongAccount }
        return try database("wacli.db").read { db in
            let rows = try Row.fetchAll(db, sql: Self.scan, arguments: [cursor])
            let part = try gather(rows)
            let end: Int64 = part.taken > 0 ? rows[part.taken - 1]["position"] : cursor
            return Page(source: expected, end: end, more: part.taken < rows.count, records: try transferable(part.records))
        }
    }

    func slice(_ request: Request, source: Identity) throws -> Slice {
        guard request.owner == source.owner else { throw Failure.wrongAccount }
        if let store = request.store, store != source.store {
            return Slice(source: source, records: [], walk: nil, tail: nil, more: true)
        }
        return try database("wacli.db").read { db in
            switch request.step {
            case .tail:
                guard let after = request.tail, after >= 0 else { throw Failure.invalidPage }
                let rows = try Row.fetchAll(db, sql: Self.scan, arguments: [after])
                let part = try gather(rows)
                let end: Int64 = part.taken > 0 ? rows[part.taken - 1]["position"] : after
                return Slice(source: source, records: try transferable(part.records), walk: nil, tail: end, more: part.taken < rows.count)
            case .head:
                let top = try Int64.fetchOne(db, sql: Self.topSQL) ?? 0
                let rows = try Row.fetchAll(db, sql: Self.headSQL)
                let part = try gather(rows)
                let reached = part.taken > 0 ? Position(time: rows[part.taken - 1]["ts"], row: rows[part.taken - 1]["position"]) : Position(time: 0, row: 0)
                return Slice(source: source, records: try transferable(part.records), walk: reached, tail: top, more: part.taken < rows.count)
            case .walk:
                guard let from = request.walk else { throw Failure.invalidPage }
                let rows = try Row.fetchAll(db, sql: Self.walkSQL, arguments: [from.time, from.row])
                let part = try gather(rows)
                let reached = part.taken > 0 ? Position(time: rows[part.taken - 1]["ts"], row: rows[part.taken - 1]["position"]) : from
                return Slice(source: source, records: try transferable(part.records), walk: reached, tail: nil, more: part.taken < rows.count)
            }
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

struct WhatsAppArchiveProgress: Codable, Equatable {
    var owner: String
    var store: String?
    var tail: Int64?
    var walk: WhatsAppPeerArchive.Position?
    var walked = false
    var delivered = 0

    init(owner: String) {
        self.owner = owner
    }

    var started: Bool { store != nil && tail != nil && (walked || walk != nil) }
    var caughtUp: Bool { started && walked }

    static func file(in directory: URL) -> URL {
        directory.appending(path: "hub-archive.json")
    }

    static func load(_ file: URL) -> Self? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(_ file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}

struct WhatsAppArchivePass {
    static let requestLimit = 20

    private(set) var progress: WhatsAppArchiveProgress
    private(set) var requests = 0
    private(set) var delivered = 0
    private(set) var restarted = false
    private var drained = false

    init(resuming progress: WhatsAppArchiveProgress) {
        self.progress = progress
    }

    var more: Bool { !progress.caughtUp || !drained }

    var next: WhatsAppPeerArchive.Request? {
        guard requests < Self.requestLimit else { return nil }
        guard progress.started, let tail = progress.tail else {
            return .init(owner: progress.owner, store: nil, step: .head, walk: nil, tail: nil)
        }
        if !drained {
            return .init(owner: progress.owner, store: progress.store, step: .tail, walk: nil, tail: tail)
        }
        if !progress.walked {
            return .init(owner: progress.owner, store: progress.store, step: .walk, walk: progress.walk, tail: nil)
        }
        return nil
    }

    mutating func adopt(_ slice: WhatsAppPeerArchive.Slice, answering request: WhatsAppPeerArchive.Request) throws -> [WhatsAppPeerArchive.Record] {
        guard slice.source.owner == progress.owner else { throw WhatsAppPeerArchive.Failure.wrongAccount }
        guard slice.records.count <= 24 else { throw WhatsAppPeerArchive.Failure.invalidPage }
        requests += 1
        if request.step != .head, slice.source.store != progress.store {
            var fresh = WhatsAppArchiveProgress(owner: progress.owner)
            fresh.delivered = progress.delivered
            progress = fresh
            drained = false
            restarted = true
            return []
        }
        switch request.step {
        case .head:
            guard let walk = slice.walk, let tail = slice.tail, tail >= 0 else { throw WhatsAppPeerArchive.Failure.invalidPage }
            progress.store = slice.source.store
            progress.tail = tail
            progress.walk = walk
            progress.walked = !slice.more
            drained = true
        case .tail:
            guard let tail = slice.tail, let known = progress.tail, tail >= known, !slice.more || tail > known else {
                throw WhatsAppPeerArchive.Failure.invalidPage
            }
            progress.tail = tail
            drained = !slice.more
        case .walk:
            guard let walk = slice.walk, let known = progress.walk, (walk.time, walk.row) <= (known.time, known.row),
                  !slice.more || walk != known else {
                throw WhatsAppPeerArchive.Failure.invalidPage
            }
            progress.walk = walk
            progress.walked = !slice.more
        }
        delivered += slice.records.count
        progress.delivered += slice.records.count
        return slice.records
    }
}

enum WhatsAppArchiveSearch: Equatable {
    case archive(String?)
    case mac(String?)
    case nowhere

    static let prefix = "archive:"

    static func route(cursor: String?, archive: Bool, complete: Bool) -> Self {
        if let cursor, cursor.hasPrefix(prefix) {
            return archive ? .archive(String(cursor.dropFirst(prefix.count))) : .nowhere
        }
        if let cursor { return .mac(cursor) }
        return archive && complete ? .archive(nil) : .mac(nil)
    }

    static func cursor(continuing position: String?) -> String? {
        guard let position, !position.isEmpty else { return nil }
        return prefix + position
    }
}
#endif
