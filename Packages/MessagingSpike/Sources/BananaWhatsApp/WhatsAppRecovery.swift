#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation
import SQLite3

struct WhatsAppSyncEvent: Decodable {
    struct Payload: Decodable {
        let state, media, sender_jid: String?
        let code, chat_jid, msg_id, recovery, unavailable_type, fail_mode, payload: String?
    }
    let event: String
    let data: Payload?
}

struct WhatsAppChatActivity: Equatable {
    let chat: String
    let sender: String
    let recording: Bool
    let paused: Bool

    init?(_ event: WhatsAppSyncEvent, chat: String) {
        guard event.event == "chat_presence", let data = event.data, data.chat_jid == chat,
              ["paused","composing"].contains(data.state),
              let sender = data.sender_jid ?? (chat.hasSuffix("@g.us") ? nil : chat),
              !sender.isEmpty, !sender.hasSuffix("@g.us") else { return nil }
        self.chat = chat
        self.sender = sender
        recording = data.media == "audio"
        paused = data.state == "paused"
    }
}

struct WhatsAppRecovery: Equatable {
    struct Notice: Identifiable, Equatable {
        enum Kind { case waiting, unavailable, viewOnce }
        let chat: String
        let id: String
        let kind: Kind
        let observed: Date

        func label(online: Bool, now: Date) -> String {
            if kind == .viewOnce { return "Open this view-once message in WhatsApp on your phone" }
            if kind == .waiting && online && now.timeIntervalSince(observed) < 120 { return "Message still syncing…" }
            return "Content unavailable on this device"
        }
    }

    private(set) var notices = [Notice]()

    mutating func observe(_ event: WhatsAppSyncEvent, now: Date) {
        guard event.event == "warning", let data = event.data, data.code == "undecryptable_message",
              data.fail_mode != "hide", let chat = data.chat_jid, let id = data.msg_id, !id.isEmpty,
              ["@lid", "@s.whatsapp.net", "@g.us"].contains(where: chat.hasSuffix) else { return }
        let kind: Notice.Kind
        switch data.unavailable_type ?? "" {
        case "view_once": kind = .viewOnce
        case "": kind = data.recovery == "requested" ? .waiting : .unavailable
        default: kind = .unavailable
        }
        if let index = notices.firstIndex(where: { $0.chat == chat && $0.id == id }) {
            guard notices[index].kind != kind else { return }
            notices.remove(at: index)
        }
        notices.append(Notice(chat: chat, id: id, kind: kind, observed: now))
        if notices.count > 256 { notices.removeFirst(notices.count - 256) }
    }

    mutating func reconcile(_ rows: [WhatsAppText], names: WhatsAppNames) {
        guard !notices.isEmpty else { return }
        let delivered = Dictionary(grouping: rows.filter { $0.content != nil || $0.DeletedForMe || !($0.ReactionToID ?? "").isEmpty },
                                   by: { names.key($0.ChatJID) }).mapValues { Set($0.map(\.id)) }
        notices.removeAll { delivered[names.key($0.chat)]?.contains($0.id) == true }
    }
}

struct WhatsAppHistoryRepair: Sendable {
    struct Fingerprint: Equatable, Sendable {
        enum Entry: Equatable, Sendable {
            case missing
            case present(device: Int64, inode: UInt64, size: Int64,
                         modifiedSeconds: Int64, modifiedNanoseconds: Int64, header: [UInt8])
        }
        let entries: [Entry]
    }

    let store: URL
    #if os(macOS)
    var desktop = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Group Containers/group.net.whatsapp.WhatsApp.shared")
    #endif
    var onDatabaseOpen: (@Sendable () -> Void)? = nil

    private let schema = """
    CREATE TABLE IF NOT EXISTS history_classification
    (chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,
     PRIMARY KEY(chat,id,source)) WITHOUT ROWID
    """
    static let lookup = "SELECT source,kind FROM history_classification WHERE chat=? AND id=?"
    static let desktopLookup = """
    SELECT m.ZMESSAGETYPE,m.ZTEXT,i.ZMEDIALOCALPATH,i.ZTITLE FROM ZWAMESSAGE m
    JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
    LEFT JOIN ZWAMEDIAITEM i ON i.Z_PK=m.ZMEDIAITEM WHERE m.ZSTANZAID=? AND c.ZCONTACTJID=? LIMIT 2
    """

    private static func databaseTargets(for file: URL) -> [(String, Int)] {
        let base = file.path(percentEncoded: false)
        return [
            (base, 100),
            (base + "-wal", 32),
            (base + "-shm", 96),
            (base + "-journal", 32),
        ]
    }

    private static func readHeader(descriptor: Int32, count: Int) -> [UInt8]? {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let received = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return pread(descriptor, base.advanced(by: offset), count - offset, off_t(offset))
            }
            if received < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if received == 0 { return nil }
            offset += received
        }
        return buffer
    }

    private static func entry(at path: String, headerBytes: Int) -> Fingerprint.Entry? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        if descriptor < 0 {
            let code = errno
            return (code == ENOENT || code == ENOTDIR) ? .missing : nil
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = Int64(info.st_size)
        guard size >= 0 else { return nil }
        let want = Int(min(size, Int64(headerBytes)))
        guard let header = readHeader(descriptor: descriptor, count: want) else { return nil }
        return .present(
            device: Int64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: size,
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            header: header
        )
    }

    func fingerprint() -> Fingerprint? {
        var targets = Self.databaseTargets(for: store.appending(path: "wacli.db"))
            + Self.databaseTargets(for: store.appending(path: "banana-history.sqlite"))
        #if os(macOS)
        targets += Self.databaseTargets(for: desktop.appending(path: "ChatStorage.sqlite"))
        targets.append((desktop.appending(path: "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist").path(percentEncoded: false), 256))
        #endif
        var entries: [Fingerprint.Entry] = []
        entries.reserveCapacity(targets.count)
        for (path, headerBytes) in targets {
            guard let item = Self.entry(at: path, headerBytes: headerBytes) else { return nil }
            entries.append(item)
        }
        return Fingerprint(entries: entries)
    }

    private func withDatabase<T>(_ file: URL, writable: Bool = false, _ body: (OpaquePointer) -> T?) -> T? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let mode = writable ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(writable ? file.path(percentEncoded: false) : WhatsAppDatabase.readOnlyURI(file), &db, mode | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else { return nil }
        onDatabaseOpen?()
        sqlite3_busy_timeout(db, writable ? 2000 : 20)
        return body(db)
    }

    private func bind(_ values: [String], _ statement: OpaquePointer) -> Bool {
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { return false }
        }
        return true
    }

    func record(_ event: WhatsAppSyncEvent) -> Bool {
        guard event.event == "warning", let data = event.data, let chat = data.chat_jid,
              let id = data.msg_id, !chat.isEmpty, !id.isEmpty else { return false }
        let kind: String
        let source: String
        if data.code == "unhandled_message_payload", let payload = data.payload, !payload.isEmpty {
            source = "payload"
            kind = payload
        } else if data.code == "undecryptable_message" && (data.unavailable_type == "view_once" || data.fail_mode == "hide") {
            source = "restriction"
            kind = data.fail_mode == "hide" ? "hidden" : "viewOnce"
        } else { return false }
        return withDatabase(store.appending(path: "banana-history.sqlite"), writable: true) { db in
            guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { return false }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let sql = "INSERT INTO history_classification VALUES (?,?,?,?) ON CONFLICT(chat,id,source) DO UPDATE SET kind=excluded.kind WHERE kind!=excluded.kind"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement,
                  bind([chat,id,source,kind], statement), sqlite3_step(statement) == SQLITE_DONE else { return false }
            return sqlite3_changes(db) > 0
        } ?? false
    }

    private func desktopContent(id: String, chat: String, owner: String?, kind: String) -> [String: Any]? {
        #if os(macOS)
        let preferences = desktop.appending(path: "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist")
        guard let owner, let values = NSDictionary(contentsOf: preferences),
              values["OwnJabberID"] as? String == owner else { return nil }
        return withDatabase(desktop.appending(path: "ChatStorage.sqlite")) { db in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, Self.desktopLookup, -1, &statement, nil) == SQLITE_OK,
                  let statement, bind([id,chat], statement), sqlite3_step(statement) == SQLITE_ROW else { return nil }
            let type = sqlite3_column_int(statement, 0)
            func field(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
            let text = field(1), path = field(2), caption = field(3)
            guard sqlite3_step(statement) == SQLITE_DONE else { return nil }
            if kind == "desktopText", [0,7].contains(type), !text.isEmpty { return ["Text": text, "DisplayText": text] }
            guard (kind == "desktopPhoto" && type == 1) || (kind == "desktopSticker" && type == 15), !path.isEmpty else { return nil }
            let file = desktop.appending(path: "Message").appending(path: path).standardizedFileURL.resolvingSymlinksInPath()
            let media = desktop.appending(path: "Message/Media").resolvingSymlinksInPath()
            guard file.pathComponents.count > media.pathComponents.count,
                  file.pathComponents.starts(with: media.pathComponents), (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return ["MediaType": type == 1 ? "image" : "sticker", "MediaCaption": caption, "BananaMediaFile": file.path(percentEncoded: false)]
        }
        #else
        return nil
        #endif
    }

    static let participantLookup = "SELECT user_jid FROM group_participants WHERE group_jid=? ORDER BY user_jid"

    func participantIDs(in chat: String) -> [String] {
        withDatabase(store.appending(path: "wacli.db")) { db in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, Self.participantLookup, -1, &statement, nil) == SQLITE_OK,
                  let statement, bind([chat], statement) else { return nil }
            var ids = [String]()
            while sqlite3_step(statement) == SQLITE_ROW {
                if let id = sqlite3_column_text(statement, 0) { ids.append(String(cString: id)) }
            }
            return ids
        } ?? []
    }

    static let locationLookup = "SELECT latitude,longitude,name,address,is_live FROM message_locations r WHERE chat_jid=? AND msg_id=? AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=r.chat_jid AND p.msg_id=r.msg_id)"

    private func attachLocations(_ indices: [Int], to rows: inout [[String: Any]], db: OpaquePointer) {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, Self.locationLookup, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        for index in indices {
            sqlite3_reset(statement)
            guard let chat = rows[index]["ChatJID"] as? String, let id = rows[index]["MsgID"] as? String,
                  bind([chat, id], statement), sqlite3_step(statement) == SQLITE_ROW else { continue }
            let latitude = sqlite3_column_double(statement, 0), longitude = sqlite3_column_double(statement, 1)
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { continue }
            rows[index]["BananaLocation"] = ["latitude": latitude, "longitude": longitude,
                "name": sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? "",
                "address": sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? "",
                "live": sqlite3_column_int(statement, 4) != 0] as [String: Any]
        }
    }

    static let pollLookup = "SELECT question,options_json,selectable_count FROM polls r WHERE chat_jid=? AND msg_id=? AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=r.chat_jid AND p.msg_id=r.msg_id)"
    static let ballotLookup = "SELECT voter_jid,selected_options_json FROM poll_votes v WHERE chat_jid=? AND poll_msg_id=? AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=v.chat_jid AND p.msg_id IN (v.poll_msg_id,v.vote_msg_id)) ORDER BY ts DESC"
    static let voteLookup = "SELECT poll_msg_id FROM poll_votes WHERE chat_jid=? AND vote_msg_id=? LIMIT 1"

    private static func mayBePoll(kind: String?, text: String) -> Bool {
        kind?.hasPrefix("poll") == true || text.hasPrefix("Poll: ") || text == "Poll vote" || text.hasPrefix("Voted: ")
    }

    static func needsLookup(_ row: WhatsAppText) -> Bool {
        guard !row.DeletedForMe, !row.Revoked else { return false }
        return row.hasMissingPayload || ["location", "live_location"].contains(row.MediaType)
            || mayBePoll(kind: row.PayloadKind, text: row.Text)
    }

    func withMessageDetails(_ data: Data, names: WhatsAppNames) -> Data {
        guard var envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var page = envelope["data"] as? [String: Any], var rows = page["messages"] as? [[String: Any]] else { return data }
        func candidate(_ row: [String: Any]) -> Bool {
            let text = row["Text"] as? String ?? ""
            return row["DeletedForMe"] as? Bool == false && row["Revoked"] as? Bool == false &&
                row["PayloadKind"] as? String != "viewOnce" && row["BananaArchiveNotice"] == nil &&
                Self.mayBePoll(kind: row["PayloadKind"] as? String, text: text)
        }
        let indices = rows.indices.filter { index in
            let row = rows[index]
            return ["location", "live_location"].contains(row["MediaType"] as? String ?? "") &&
                row["Revoked"] as? Bool == false && row["DeletedForMe"] as? Bool == false &&
                row["PayloadKind"] as? String != "viewOnce" && row["BananaArchiveNotice"] == nil
        }
        let hasPolls = rows.contains(where: candidate)
        guard hasPolls || !indices.isEmpty else { return data }
        return withDatabase(store.appending(path: "wacli.db")) { db in
            if !indices.isEmpty { attachLocations(indices, to: &rows, db: db) }
            func output() -> Data? {
                page["messages"] = rows
                envelope["data"] = page
                return try? JSONSerialization.data(withJSONObject: envelope)
            }
            guard hasPolls else { return output() }
            var polls, votes, targets: OpaquePointer?
            defer { sqlite3_finalize(polls); sqlite3_finalize(votes); sqlite3_finalize(targets) }
            guard sqlite3_prepare_v2(db, Self.pollLookup, -1, &polls, nil) == SQLITE_OK, let polls,
                  sqlite3_prepare_v2(db, Self.ballotLookup, -1, &votes, nil) == SQLITE_OK, let votes,
                  sqlite3_prepare_v2(db, Self.voteLookup, -1, &targets, nil) == SQLITE_OK, let targets else { return indices.isEmpty ? nil : output() }
            func field(_ stmt: OpaquePointer, _ col: Int32) -> String {
                sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
            }
            func query(_ stmt: OpaquePointer, _ chat: String, _ id: String) -> Bool {
                sqlite3_reset(stmt)
                return bind([chat, id], stmt) && sqlite3_step(stmt) == SQLITE_ROW
            }
            var displayed = Set<[String]>()
            var updates = [(Int, String, String)]()
            for i in rows.indices where candidate(rows[i]) {
                guard let chat = rows[i]["ChatJID"] as? String, let id = rows[i]["MsgID"] as? String else { continue }
                if query(polls, chat, id),
                   let options = try? JSONDecoder().decode([String].self, from: Data(field(polls, 1).utf8)) {
                    var ballots = [String: [String]]()
                    var incomplete = false
                    if query(votes, chat, id) {
                        repeat {
                            let voter = names.key(field(votes, 0))
                            guard ballots[voter] == nil else { continue }
                            let value = try? JSONSerialization.jsonObject(with: Data(field(votes, 1).utf8))
                            if let selected = value as? [String] { ballots[voter] = selected }
                            else {
                                ballots[voter] = (value as? [String: Any])?["selected"] as? [String] ?? []
                                incomplete = true
                            }
                        } while sqlite3_step(votes) == SQLITE_ROW
                    }
                    rows[i]["BananaPoll"] = ["question": field(polls, 0), "options": options, "limit": Int(sqlite3_column_int(polls, 2)), "ballots": ballots, "incomplete": incomplete] as [String: Any]
                    displayed.insert([chat,id])
                } else if let kind = rows[i]["PayloadKind"] as? String, kind.hasPrefix("pollVote:") {
                    updates.append((i,chat,String(kind.dropFirst(9))))
                } else if query(targets, chat, id) {
                    updates.append((i,chat,field(targets, 0)))
                }
            }
            guard !displayed.isEmpty || !updates.isEmpty else { return indices.isEmpty ? nil : output() }
            for (index,chat,id) in updates {
                if displayed.contains([chat,id]) { rows[index]["PayloadKind"] = "pollUpdateApplied" }
                else if query(polls, chat, id) {
                    rows[index]["BananaArchiveNotice"] = "Vote updated · " + field(polls, 0)
                    rows[index]["BananaPollTarget"] = id
                }
                else { rows[index]["BananaArchiveNotice"] = "Vote received · Original poll unavailable" }
            }
            return output()
        } ?? data
    }

    func applying(to data: Data, owner: String?) -> Data {
        let database = store.appending(path: "banana-history.sqlite")
        guard FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) else { return data }
        return withDatabase(database) { db -> Data? in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, Self.lookup, -1, &statement, nil) == SQLITE_OK, let statement,
                  var envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  var page = envelope["data"] as? [String: Any], let rows = page["messages"] as? [[String: Any]] else { return nil }
            var changed = false
            let output = rows.compactMap { row -> [String: Any]? in
                guard row["DeletedForMe"] as? Bool == false, row["Revoked"] as? Bool == false,
                      ["","(message)"].contains(row["DisplayText"] as? String ?? ""),
                      ["Text","MediaType","MediaCaption","Filename","ReactionToID"].allSatisfy({ (row[$0] as? String ?? "").isEmpty }),
                      let chat = row["ChatJID"] as? String, let id = row["MsgID"] as? String else { return row }
                sqlite3_reset(statement)
                guard bind([chat,id], statement) else { return row }
                var kinds = [String: String]()
                while sqlite3_step(statement) == SQLITE_ROW {
                    kinds[String(cString: sqlite3_column_text(statement, 0))] = String(cString: sqlite3_column_text(statement, 1))
                }
                guard !kinds.isEmpty else { return row }
                var result = row
                let unclassified = WhatsAppText.unclassifiedKinds.contains(row["PayloadKind"] as? String ?? "")
                if let restriction = kinds["restriction"] {
                    if restriction == "hidden" { changed = true; return nil }
                    result["BananaArchiveNotice"] = "Open this view-once message in WhatsApp on your phone"
                } else if kinds["desktop"] == "deleted" { result["Revoked"] = true }
                else if !unclassified { return row }
                else if kinds["appliedEdit"] != nil { changed = true; return nil }
                else if kinds["desktop"]?.hasPrefix("group:") == true { result["BananaArchiveNotice"] = "Group update" }
                else if kinds["desktop"] == "historyNotice" { result["PayloadKind"] = "messageHistoryNotice" }
                else if kinds["desktop"] == "notice" { result["BananaArchiveNotice"] = "WhatsApp notice" }
                else if kinds["payload"] == nil, let kind = kinds["desktop"], let fields = desktopContent(id: id, chat: chat, owner: owner, kind: kind) {
                    result.merge(fields) { _, new in new }
                } else if let payload = kinds["payload"] {
                    let controls: Set<String> = ["senderKeyDistributionMessage","protocolMessage:APP_STATE_SYNC_KEY_SHARE","protocolMessage:HISTORY_SYNC_NOTIFICATION","protocolMessage:PEER_DATA_OPERATION_REQUEST_RESPONSE_MESSAGE"]
                    if controls.contains(payload) { changed = true; return nil }
                    result["PayloadKind"] = payload
                } else { return row }
                changed = true
                return result
            }
            guard changed else { return data }
            page["messages"] = output
            envelope["data"] = page
            return try? JSONSerialization.data(withJSONObject: envelope)
        } ?? data
    }
}

#endif
