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
        var rows: Int? = nil
        var count: Bool? = nil
    }

    struct Key: Codable, Hashable {
        let chat: String
        let id: String

        var bytes: Int { chat.utf8.count + id.utf8.count + 24 }
    }

    struct Slice: Codable {
        let source: Identity
        var records: [Record]
        var removed: [Key]? = nil
        let walk: Position?
        let tail: Int64?
        let more: Bool
        var stale: Bool? = nil
        var left: Int? = nil
    }

    struct RecentRequest: Codable, Equatable {
        static let operation = "whatsapp.archive.recent.v1"
        let owner: String
        let store: String?
        let chats: [String]
        let depth: Int
    }

    struct RecentSlice: Codable {
        let source: Identity
        var records: [Record]
        var removed: [Key]? = nil
        let covered: Int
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
    static let fields = """
        m.rowid AS position,m.chat_jid,m.msg_id,c.kind,c.name,c.archived,m.ts,m.from_me,
        \((text.map { "CAST(m." + $0 + " AS TEXT) AS " + $0 } + blobs.map { "m." + $0 }).joined(separator: ",")),m.revoked,m.deleted_for_me,m.deleted_at,m.payload_purged_at
        """
    static let selection = "SELECT " + fields + " FROM messages m JOIN chats c ON c.jid=m.chat_jid"
    static let changesSQL = """
        SELECT g.operation,g.chat_jid AS was_chat,g.msg_id AS was_id,
        COALESCE(NULLIF(g.new_chat_jid,''),g.chat_jid) AS now_chat,COALESCE(NULLIF(g.new_msg_id,''),g.msg_id) AS now_id,g.sequence,\(fields)
        FROM message_changes g
        LEFT JOIN messages m ON m.chat_jid=COALESCE(NULLIF(g.new_chat_jid,''),g.chat_jid) AND m.msg_id=COALESCE(NULLIF(g.new_msg_id,''),g.msg_id)
        LEFT JOIN chats c ON c.jid=m.chat_jid
        WHERE g.sequence>? ORDER BY g.sequence LIMIT ?
        """
    static let feedSQL = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='message_changes'"
    static let highSQL = "SELECT COALESCE((SELECT seq FROM sqlite_sequence WHERE name='message_changes'),0)"
    static let floorSQL = "SELECT max(floor,COALESCE((SELECT sequence FROM message_changes WHERE recorded_at<=? ORDER BY recorded_at DESC,sequence DESC LIMIT 1),0)) FROM change_state WHERE id=1"
    static let retention: Int64 = 30 * 24 * 60 * 60
    static let upsert = """
        INSERT INTO messages(chat_jid,msg_id,ts,from_me,\(columns.joined(separator: ",")))
        VALUES(\(Array(repeating: "?", count: columns.count + 4).joined(separator: ",")))
        ON CONFLICT(chat_jid,msg_id) DO UPDATE SET \((["ts", "from_me"] + columns).map { $0 + "=excluded." + $0 }.joined(separator: ","))
        """
    static let removeSQL = "DELETE FROM messages WHERE chat_jid=? AND msg_id=?"
    static let latestSQL = "UPDATE chats SET last_message_ts=(SELECT MAX(ts) FROM messages WHERE chat_jid=chats.jid) WHERE jid=?"
    static let copiedChatsSQL = """
        DELETE FROM chats WHERE jid IN (SELECT DISTINCT chat_jid FROM messages WHERE rowid<=?)
        AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.chat_jid=chats.jid AND m.rowid>?)
        """
    static let copiedSQL = "DELETE FROM messages WHERE rowid<=?"
    static let scan = selection + " WHERE m.rowid>? ORDER BY m.rowid LIMIT 25"
    static let headSQL = selection + " ORDER BY m.ts DESC,m.rowid DESC LIMIT ?"
    static let walkSQL = selection + " WHERE (m.ts,m.rowid)<(?,?) ORDER BY m.ts DESC,m.rowid DESC LIMIT ?"
    static let leftSQL = "SELECT COUNT(*) FROM messages m WHERE (m.ts,m.rowid)<(?,?)"
    static let recentSQL = selection + " WHERE m.chat_jid=? ORDER BY m.ts DESC,m.rowid DESC LIMIT ?"
    static let pageRecords = 24
    static let largePageRecords = 2_000

    static func rows(_ asked: Int?) -> Int {
        min(max(asked ?? pageRecords, 1), largePageRecords)
    }

    static func removals(_ rows: Int) -> Int {
        max(64, rows * 2)
    }
    static let pageBytes = 512_000
    static let topSQL = "SELECT MAX(rowid) FROM messages"
    static let deviceTableSQL = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='whatsmeow_device'"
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
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { throw Failure.unavailable }
        var config = Configuration()
        config.readonly = !writable
        config.busyMode = .timeout(1)
        #if os(iOS)
        config.observesSuspensionNotifications = true
        #endif
        return try DatabaseQueue(path: file.path(percentEncoded: false), configuration: config)
    }

    func identity() throws -> Identity {
        let owner: String
        if let receiver {
            guard try linkedDevices() == 0 else { throw Failure.unavailable }
            owner = receiver
        } else {
            #if BANANA_FEATURE_WHATSAPP
            let ids = try database("session.db").read { try String.fetchAll($0, sql: Self.ownerSQL) }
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
        guard FileManager.default.fileExists(atPath: directory.appending(path: "session.db").path(percentEncoded: false)) else { return 0 }
        return try database("session.db").read { db in
            guard try Int.fetchOne(db, sql: Self.deviceTableSQL) != nil else { return 0 }
            return try String.fetchAll(db, sql: Self.ownerSQL).count
        }
    }

    func highestRow() throws -> Int64 {
        try database("wacli.db").read { try Int64.fetchOne($0, sql: Self.topSQL) ?? 0 }
    }

    func holdsMessages() throws -> Bool {
        try database("wacli.db").read { try Int.fetchOne($0, sql: Self.anySQL) != nil }
    }

    static let restrictedSQL = "SELECT 1 FROM history_classification WHERE chat=? AND id=? AND source='restriction'"

    private func transferable(_ records: [Record]) throws -> [Record] {
        let visible = records.filter { $0.fields.count == Self.text.count && $0.fields[Self.text.firstIndex(of: "banana_payload_kind")!] != "viewOnce" }
        guard !visible.isEmpty, FileManager.default.fileExists(atPath: directory.appending(path: "banana-history.sqlite").path(percentEncoded: false)) else { return visible }
        return try database("banana-history.sqlite").read { db in
            try visible.filter { try Int.fetchOne(db, sql: Self.restrictedSQL, arguments: [$0.chat,$0.id]) == nil }
        }
    }

    private struct Batch {
        var records: [Record] = []
        var removed: [Key] = []
        var taken = 0
        var bytes = 0
    }

    private func gather(_ rows: [Row], changes: Bool = false, limit: Int = pageRecords, room: Int = pageBytes) throws -> Batch {
        var batch = Batch()
        var size = 0
        var seen = Set<Key>()
        for row in rows.prefix(limit) {
            if size >= room, batch.taken > 0 { break }
            if changes {
                let was = Key(chat: row["was_chat"], id: row["was_id"])
                let now = Key(chat: row["now_chat"], id: row["now_id"])
                if was != now {
                    batch.removed.append(was)
                    size += was.bytes
                }
                guard (row["position"] as Int64?) != nil else {
                    batch.removed.append(now)
                    size += now.bytes
                    batch.taken += 1
                    continue
                }
                guard (row["kind"] as String?) != nil, seen.insert(now).inserted else {
                    batch.taken += 1
                    continue
                }
            }
            let hidden: Bool = row["revoked"] || row["deleted_for_me"]
            let type: String? = row["banana_payload_kind"]
            if hidden || (row["deleted_at"] as Int64?) != nil || (row["payload_purged_at"] as Int64?) != nil || type == "viewOnce" {
                let key = Key(chat: row["chat_jid"], id: row["msg_id"])
                batch.removed.append(key)
                size += key.bytes
                batch.taken += 1
                continue
            }
            let record = Record(chat: row["chat_jid"], id: row["msg_id"], kind: row["kind"], name: row["name"] ?? "", archived: row["archived"], time: row["ts"], mine: row["from_me"], fields: Self.text.map { row[$0] as String? }, media: Self.blobs.map { row[$0] as Data? })
            let bytes = try JSONEncoder().encode(record).count
            if size + bytes > room && !batch.records.isEmpty { break }
            guard bytes < 900_000 else { throw Failure.invalidPage }
            batch.taken += 1
            size += bytes
            batch.records.append(record)
        }
        batch.bytes = size
        return batch
    }

    private func released(_ batch: Batch) throws -> (records: [Record], removed: [Key]) {
        let kept = try transferable(batch.records)
        let allowed = Set(kept.map { Key(chat: $0.chat, id: $0.id) })
        let held = batch.records.map { Key(chat: $0.chat, id: $0.id) }.filter { !allowed.contains($0) }
        return (kept, batch.removed + held)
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

    func slice(_ request: Request, source: Identity, now: Date = Date()) throws -> Slice {
        guard request.owner == source.owner else { throw Failure.wrongAccount }
        if let store = request.store, store != source.store {
            return Slice(source: source, records: [], walk: nil, tail: nil, more: true)
        }
        let limit = Self.rows(request.rows)
        return try database("wacli.db").read { db in
            guard try Int.fetchOne(db, sql: Self.feedSQL) != nil else { throw Failure.unavailable }
            switch request.step {
            case .tail:
                guard let after = request.tail, after >= 0 else { throw Failure.invalidPage }
                let floor = try Int64.fetchOne(db, sql: Self.floorSQL, arguments: [Int64(now.timeIntervalSince1970) - Self.retention]) ?? 0
                let high = try Int64.fetchOne(db, sql: Self.highSQL) ?? 0
                guard after >= floor, after <= high else {
                    return Slice(source: source, records: [], walk: nil, tail: nil, more: true, stale: true)
                }
                let rows = try Row.fetchAll(db, sql: Self.changesSQL, arguments: [after, limit + 1])
                let part = try gather(rows, changes: true, limit: limit)
                let out = try released(part)
                let end: Int64 = part.taken > 0 ? rows[part.taken - 1]["sequence"] : after
                return Slice(source: source, records: out.records, removed: out.removed, walk: nil, tail: end, more: part.taken < rows.count)
            case .head:
                let high = try Int64.fetchOne(db, sql: Self.highSQL) ?? 0
                let rows = try Row.fetchAll(db, sql: Self.headSQL, arguments: [limit + 1])
                let part = try gather(rows, limit: limit)
                let out = try released(part)
                let reached = part.taken > 0 ? Position(time: rows[part.taken - 1]["ts"], row: rows[part.taken - 1]["position"]) : Position(time: 0, row: 0)
                let more = part.taken < rows.count
                let left = request.count == true && more ? try Int.fetchOne(db, sql: Self.leftSQL, arguments: [reached.time, reached.row]) : nil
                return Slice(source: source, records: out.records, removed: out.removed, walk: reached, tail: high, more: more, left: left)
            case .walk:
                guard let from = request.walk else { throw Failure.invalidPage }
                let rows = try Row.fetchAll(db, sql: Self.walkSQL, arguments: [from.time, from.row, limit + 1])
                let part = try gather(rows, limit: limit)
                let out = try released(part)
                let reached = part.taken > 0 ? Position(time: rows[part.taken - 1]["ts"], row: rows[part.taken - 1]["position"]) : from
                let more = part.taken < rows.count
                let left = request.count == true && more ? try Int.fetchOne(db, sql: Self.leftSQL, arguments: [reached.time, reached.row]) : nil
                return Slice(source: source, records: out.records, removed: out.removed, walk: reached, tail: nil, more: more, left: left)
            }
        }
    }

    func recent(_ request: RecentRequest, source: Identity) throws -> RecentSlice {
        guard request.owner == source.owner else { throw Failure.wrongAccount }
        guard !request.chats.isEmpty else { throw Failure.invalidPage }
        if let store = request.store, store != source.store {
            return RecentSlice(source: source, records: [], covered: 0)
        }
        let depth = min(max(request.depth, 1), WhatsAppArchiveRecent.depth)
        let seats = WhatsAppArchiveRecent.recordsPerReply
        return try database("wacli.db").read { db in
            guard try Int.fetchOne(db, sql: Self.feedSQL) != nil else { throw Failure.unavailable }
            var all = Batch()
            var covered = 0
            for chat in request.chats.prefix(WhatsAppArchiveRecent.chatsPerRequest) {
                let rows = try Row.fetchAll(db, sql: Self.recentSQL, arguments: [chat, depth])
                let room = Self.pageBytes - all.bytes
                if covered > 0, all.records.count + all.removed.count + rows.count > seats { break }
                var part = Batch()
                do {
                    part = try gather(rows, limit: seats, room: covered == 0 ? Self.pageBytes : room)
                } catch Failure.invalidPage {
                    part = Batch()
                }
                if covered > 0, part.taken < rows.count || part.bytes > room { break }
                all.records += part.records
                all.removed += part.removed
                all.bytes += part.bytes
                covered += 1
            }
            let out = try released(all)
            return RecentSlice(source: source, records: out.records, removed: out.removed, covered: covered)
        }
    }

    func receive(_ records: [Record], removing removed: [Key], from source: Identity, into expected: Identity,
                 limit: Int = pageRecords) throws {
        guard receiver != nil, try identity() == expected, source.owner == expected.owner else { throw Failure.wrongAccount }
        guard records.count <= limit, removed.count <= Self.removals(limit) else { throw Failure.invalidPage }
        let records = try transferable(records)
        if records.isEmpty && removed.isEmpty { return }
        try database("wacli.db", writable: true).write { db in
            for key in removed {
                try db.execute(sql: Self.removeSQL, arguments: [key.chat, key.id])
                if db.changesCount > 0 { try db.execute(sql: Self.latestSQL, arguments: [key.chat]) }
            }
            for row in records {
                guard row.fields.count == Self.text.count, row.media.count == Self.blobs.count, !row.chat.isEmpty, !row.id.isEmpty else { throw Failure.invalidPage }
                if try Int.fetchOne(db, sql: Self.purgeSQL, arguments: [row.chat,row.id]) != nil { continue }
                try db.execute(sql: Self.chatSQL, arguments: [row.chat,row.kind,row.name,row.archived,row.time])
                var args: StatementArguments = [row.chat,row.id,row.time,row.mine]
                args += StatementArguments(row.fields)
                args += StatementArguments(row.media)
                try db.execute(sql: Self.upsert, arguments: args)
                try db.execute(sql: Self.touchSQL, arguments: [row.time,row.chat,row.time])
            }
        }
    }

    func removeCopied(through row: Int64) throws {
        try database("wacli.db", writable: true).write { db in
            try db.execute(sql: Self.copiedChatsSQL, arguments: [row, row])
            try db.execute(sql: Self.copiedSQL, arguments: [row])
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
    struct Recent: Codable, Equatable {
        var pending: [String]
        var chats: Int
        var delivered = 0
    }

    struct Source: Codable, Equatable {
        var tail: Int64?
        var walk: WhatsAppPeerArchive.Position?
        var walked = false
        var recent: Recent?
        var left: Int?

        var started: Bool { tail != nil && (walked || walk != nil) }
    }

    var owner: String
    var current: String?
    var sources: [String: Source] = [:]
    var delivered = 0
    var copiedThrough: Int64?

    init(owner: String) {
        self.owner = owner
    }

    var started: Bool { sources.values.contains(where: \.started) }
    var complete: Bool { sources.values.contains { $0.started && $0.walked } }
    var caughtUp: Bool { current.flatMap { sources[$0] }.map { $0.started && $0.walked } ?? false }
    var left: Int? { current.flatMap { sources[$0] }.flatMap { $0.walked ? 0 : $0.left } }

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

enum WhatsAppArchivePace: String, Equatable {
    case fast, gentle

    init(local: Bool) {
        self = local ? .fast : .gentle
    }

    static let idle = 60

    var requests: Int { self == .fast ? WhatsAppArchivePass.requestLimit : 1 }

    var rows: Int? { self == .fast ? WhatsAppPeerArchive.largePageRecords : nil }

    func pause(more: Bool) -> Int {
        guard more else { return Self.idle }
        return self == .fast ? 0 : 5
    }

    static func retry(after failures: Int) -> Int {
        min(idle, 5 << min(max(failures, 1) - 1, 4))
    }
}

enum WhatsAppArchiveStatus {
    static func line(left: Int?, rate: Double?, caughtUp: Bool, paused: Bool) -> String? {
        if caughtUp { return nil }
        if paused { return "Backfill paused" }
        guard let left, let rate, left > 0, rate > 0 else { return "Backfilling" }
        return "Backfilling, about \(span(Double(left) / rate)) left"
    }

    static func span(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 90 { return "\(minutes) min" }
        return "\(Int((seconds / 3_600).rounded())) h"
    }
}

enum WhatsAppArchiveRecent {
    static let depth = 75
    static let days = 7
    static let chatsPerRequest = 32
    static let recordsPerReply = 300
    static let requestsPerPass = 20
    static let declinedPause: TimeInterval = 3_600

    struct Candidate {
        var jid: String
        var unread: Bool
        var lastMessageMS: Int64
    }

    static func plan(_ chats: [Candidate], now: Date) -> [String] {
        let since = Int64(now.timeIntervalSince1970 * 1_000) - Int64(days) * 86_400_000
        var seen = Set<String>()
        return chats.filter { !$0.jid.isEmpty && ($0.unread || $0.lastMessageMS >= since) }
            .sorted {
                if $0.unread != $1.unread { return $0.unread }
                if $0.lastMessageMS != $1.lastMessageMS { return $0.lastMessageMS > $1.lastMessageMS }
                return $0.jid < $1.jid
            }
            .map(\.jid)
            .filter { seen.insert($0).inserted }
    }
}

struct WhatsAppArchivePass {
    static let requestLimit = 20

    struct Change {
        var records: [WhatsAppPeerArchive.Record] = []
        var removed: [WhatsAppPeerArchive.Key] = []
    }

    private(set) var progress: WhatsAppArchiveProgress
    private(set) var requests = 0
    private(set) var delivered = 0
    private(set) var removed = 0
    private(set) var restarted = false
    private(set) var switched = false
    private(set) var recentRequests = 0
    private(set) var recentDelivered = 0
    private(set) var recentChats = 0
    private(set) var recentFinished = false
    private(set) var recentDeclined = false
    private var recentPlan: [String]?
    private var drained = false
    private var counted = false
    var rows: Int?

    init(resuming progress: WhatsAppArchiveProgress, recent plan: [String]? = nil) {
        self.progress = progress
        recentPlan = plan
        offerRecent()
    }

    var more: Bool { !progress.caughtUp || !drained || recentPending }

    private var recentPending: Bool {
        guard recentPlan != nil, let store = progress.current, let source = progress.sources[store], source.started else { return false }
        return source.recent?.pending.isEmpty == false
    }

    var recent: WhatsAppPeerArchive.RecentRequest? {
        guard recentPending, recentRequests < WhatsAppArchiveRecent.requestsPerPass,
              let store = progress.current, let pending = progress.sources[store]?.recent?.pending else { return nil }
        return .init(owner: progress.owner, store: store, chats: Array(pending.prefix(WhatsAppArchiveRecent.chatsPerRequest)),
                     depth: WhatsAppArchiveRecent.depth)
    }

    mutating func declineRecent() {
        recentPlan = nil
        recentDeclined = true
    }

    private mutating func offerRecent() {
        guard let recentPlan, let store = progress.current, var source = progress.sources[store], source.started else { return }
        if let planned = source.recent {
            guard source.walked, !planned.pending.isEmpty else { return }
            source.recent?.pending = []
        } else {
            source.recent = .init(pending: source.walked ? [] : recentPlan, chats: source.walked ? 0 : recentPlan.count)
        }
        progress.sources[store] = source
        if source.recent?.pending.isEmpty == true { recentFinished = true }
    }

    mutating func adopt(_ slice: WhatsAppPeerArchive.RecentSlice, answering request: WhatsAppPeerArchive.RecentRequest) throws -> Change {
        guard slice.source.owner == progress.owner else { throw WhatsAppPeerArchive.Failure.wrongAccount }
        let seats = WhatsAppArchiveRecent.recordsPerReply
        guard slice.records.count <= seats, (slice.removed?.count ?? 0) <= seats else { throw WhatsAppPeerArchive.Failure.invalidPage }
        recentRequests += 1
        let store = slice.source.store
        if request.store != store {
            progress.current = store
            drained = false
            switched = true
            offerRecent()
            return Change()
        }
        guard var source = progress.sources[store], var planned = source.recent,
              (1...request.chats.count).contains(slice.covered),
              planned.pending.prefix(slice.covered).elementsEqual(request.chats.prefix(slice.covered)) else {
            throw WhatsAppPeerArchive.Failure.invalidPage
        }
        let answered = Set(request.chats.prefix(slice.covered))
        guard slice.records.allSatisfy({ answered.contains($0.chat) }),
              (slice.removed ?? []).allSatisfy({ answered.contains($0.chat) }) else { throw WhatsAppPeerArchive.Failure.invalidPage }
        planned.pending.removeFirst(slice.covered)
        planned.delivered += slice.records.count
        source.recent = planned
        progress.sources[store] = source
        recentDelivered += slice.records.count
        recentChats += slice.covered
        removed += slice.removed?.count ?? 0
        if planned.pending.isEmpty { recentFinished = true }
        return Change(records: slice.records, removed: slice.removed ?? [])
    }

    var next: WhatsAppPeerArchive.Request? {
        guard requests < Self.requestLimit else { return nil }
        let store = progress.current
        guard let store, let source = progress.sources[store], source.started, let tail = source.tail else {
            return .init(owner: progress.owner, store: store, step: .head, walk: nil, tail: nil, rows: rows, count: counted ? nil : true)
        }
        if recentPending { return nil }
        if !drained {
            return .init(owner: progress.owner, store: store, step: .tail, walk: nil, tail: tail, rows: rows)
        }
        if !source.walked {
            return .init(owner: progress.owner, store: store, step: .walk, walk: source.walk, tail: nil, rows: rows, count: counted ? nil : true)
        }
        return nil
    }

    mutating func adopt(_ slice: WhatsAppPeerArchive.Slice, answering request: WhatsAppPeerArchive.Request) throws -> Change {
        guard slice.source.owner == progress.owner else { throw WhatsAppPeerArchive.Failure.wrongAccount }
        let limit = WhatsAppPeerArchive.rows(request.rows)
        guard slice.records.count <= limit, (slice.removed?.count ?? 0) <= WhatsAppPeerArchive.removals(limit) else {
            throw WhatsAppPeerArchive.Failure.invalidPage
        }
        requests += 1
        let store = slice.source.store
        if let asked = request.store, asked != store {
            progress.current = store
            drained = false
            switched = true
            return Change()
        }
        progress.current = store
        if slice.stale == true {
            progress.sources[store] = nil
            drained = false
            restarted = true
            return Change()
        }
        var source = progress.sources[store] ?? .init()
        switch request.step {
        case .head:
            guard let walk = slice.walk, let tail = slice.tail, tail >= 0 else { throw WhatsAppPeerArchive.Failure.invalidPage }
            source = .init(tail: tail, walk: walk, walked: !slice.more, left: slice.left.map { max($0, 0) })
            counted = request.count == true
            drained = true
        case .tail:
            guard let tail = slice.tail, let known = source.tail, tail >= known, !slice.more || tail > known else {
                throw WhatsAppPeerArchive.Failure.invalidPage
            }
            source.tail = tail
            drained = !slice.more
        case .walk:
            guard let walk = slice.walk, let known = source.walk, (walk.time, walk.row) <= (known.time, known.row),
                  !slice.more || walk != known else {
                throw WhatsAppPeerArchive.Failure.invalidPage
            }
            source.walk = walk
            source.walked = !slice.more
            let taken = slice.records.count + (slice.removed?.count ?? 0)
            source.left = slice.left.map { max($0, 0) } ?? source.left.map { max($0 - taken, 0) }
            if request.count == true { counted = true }
        }
        progress.sources[store] = source
        delivered += slice.records.count
        removed += slice.removed?.count ?? 0
        progress.delivered += slice.records.count
        offerRecent()
        return Change(records: slice.records, removed: slice.removed ?? [])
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
