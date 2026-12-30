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
                         modifiedSeconds: Int64, modifiedNanoseconds: Int64,
                         changedSeconds: Int64, changedNanoseconds: Int64)
        }
        let entries: [Entry]
    }
    final class Metrics {
        var databaseOpens = 0
        var queries = 0
        var plistReads = 0
        var mediaRootResolutions = 0
    }

    private struct MessageKey: Hashable {
        let chat: String
        let id: String
    }

    private struct DesktopRow {
        let type: Int32
        let text: String
        let path: String
        let caption: String
    }

    private enum DesktopMatch {
        case unique(DesktopRow)
        case ambiguous
    }

    private enum DesktopRecovered {
        case text(String)
        case media(type: String, caption: String, file: String)

        var dictionary: [String: Any] {
            switch self {
            case let .text(text):
                ["Text": text, "DisplayText": text]
            case let .media(type, caption, file):
                ["MediaType": type, "MediaCaption": caption, "BananaMediaFile": file]
            }
        }

        func apply(to row: inout WhatsAppText) {
            switch self {
            case let .text(text):
                row.Text = text
                row.DisplayText = text
            case let .media(type, caption, file):
                row.MediaType = type
                row.MediaCaption = caption
                row.BananaMediaFile = file
            }
        }
    }

    private struct PollRow {
        let question: String
        let options: [String]?
        let limit: Int
    }

    private struct BallotState {
        var ballots = [String: [String]]()
        var incomplete = false
    }

    let store: URL
    #if os(macOS)
    var desktop = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Group Containers/group.net.whatsapp.WhatsApp.shared")
    #endif
    var onDatabaseOpen: (@Sendable () -> Void)? = nil

    static let batchChunkSize = 500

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

    private static func databaseTargets(for file: URL) -> [String] {
        let base = file.path(percentEncoded: false)
        return [base, base + "-wal", base + "-journal"]
    }

    private static func entry(at path: String) -> Fingerprint.Entry? {
        var info = stat()
        guard stat(path, &info) == 0 else {
            let code = errno
            return code == ENOENT ? .missing : nil
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, access(path, R_OK) == 0 else { return nil }
        return .present(
            device: Int64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
            changedSeconds: Int64(info.st_ctimespec.tv_sec),
            changedNanoseconds: Int64(info.st_ctimespec.tv_nsec)
        )
    }

    func fingerprint() -> Fingerprint? {
        var targets = Self.databaseTargets(for: store.appending(path: "wacli.db"))
            + Self.databaseTargets(for: store.appending(path: "banana-history.sqlite"))
        #if os(macOS)
        targets += Self.databaseTargets(for: desktop.appending(path: "ChatStorage.sqlite"))
        targets.append(desktop.appending(path: "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist").path(percentEncoded: false))
        #endif
        var entries: [Fingerprint.Entry] = []
        entries.reserveCapacity(targets.count)
        for path in targets {
            guard let item = Self.entry(at: path) else { return nil }
            entries.append(item)
        }
        return Fingerprint(entries: entries)
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: max(count, 1)).joined(separator: ",")
    }

    private static func chunks(of values: [String], size: Int = batchChunkSize) -> [ArraySlice<String>] {
        guard !values.isEmpty, size > 0 else { return [] }
        return stride(from: 0, to: values.count, by: size).map { start in
            values[start..<min(start + size, values.count)]
        }
    }

    static func classificationBatchLookup(count: Int) -> String {
        "SELECT id,source,kind FROM history_classification WHERE chat=? AND id IN (\(placeholders(count)))"
    }

    static func desktopBatchLookup(count: Int) -> String {
        """
        SELECT c.ZCONTACTJID,m.ZSTANZAID,m.ZMESSAGETYPE,m.ZTEXT,i.ZMEDIALOCALPATH,i.ZTITLE FROM ZWAMESSAGE m
        JOIN ZWACHATSESSION c ON c.Z_PK=m.ZCHATSESSION
        LEFT JOIN ZWAMEDIAITEM i ON i.Z_PK=m.ZMEDIAITEM WHERE m.ZSTANZAID IN (\(placeholders(count)))
        """
    }

    static func locationBatchLookup(count: Int) -> String {
        "SELECT msg_id,latitude,longitude,name,address,is_live FROM message_locations r WHERE chat_jid=? AND msg_id IN (\(placeholders(count))) AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=r.chat_jid AND p.msg_id=r.msg_id)"
    }

    static func pollBatchLookup(count: Int) -> String {
        "SELECT msg_id,question,options_json,selectable_count FROM polls r WHERE chat_jid=? AND msg_id IN (\(placeholders(count))) AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=r.chat_jid AND p.msg_id=r.msg_id)"
    }

    static func ballotBatchLookup(count: Int) -> String {
        "SELECT poll_msg_id,voter_jid,selected_options_json FROM poll_votes v WHERE chat_jid=? AND poll_msg_id IN (\(placeholders(count))) AND NOT EXISTS (SELECT 1 FROM message_payload_purges p WHERE p.chat_jid=v.chat_jid AND p.msg_id IN (v.poll_msg_id,v.vote_msg_id)) ORDER BY ts DESC"
    }

    static func voteBatchLookup(count: Int) -> String {
        "SELECT vote_msg_id,poll_msg_id FROM poll_votes WHERE chat_jid=? AND vote_msg_id IN (\(placeholders(count)))"
    }

    private func withDatabase<T>(_ file: URL, writable: Bool = false, metrics: Metrics? = nil, _ body: (OpaquePointer) -> T?) -> T? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let mode = writable ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(writable ? file.path(percentEncoded: false) : WhatsAppDatabase.readOnlyURI(file), &db, mode | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else { return nil }
        metrics?.databaseOpens += 1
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

    private func field(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private func queryBatch(_ db: OpaquePointer, sql: String, arguments: [String], metrics: Metrics?, _ onRow: (OpaquePointer) -> Void) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement,
              bind(arguments, statement) else { return false }
        metrics?.queries += 1
        while sqlite3_step(statement) == SQLITE_ROW {
            onRow(statement)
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

    private func desktopContents(for requests: [MessageKey: String], owner: String?, metrics: Metrics?) -> [MessageKey: DesktopRecovered] {
        #if os(macOS)
        guard !requests.isEmpty, let owner else { return [:] }
        metrics?.plistReads += 1
        let preferences = desktop.appending(path: "Library/Preferences/group.net.whatsapp.WhatsApp.shared.plist")
        guard let values = NSDictionary(contentsOf: preferences),
              values["OwnJabberID"] as? String == owner else { return [:] }
        let stanzaIDs = Set(requests.keys.map(\.id)).sorted()
        return withDatabase(desktop.appending(path: "ChatStorage.sqlite"), metrics: metrics) { db in
            var matches = [MessageKey: DesktopMatch]()
            for chunk in Self.chunks(of: stanzaIDs) {
                let sql = Self.desktopBatchLookup(count: chunk.count)
                let ok = queryBatch(db, sql: sql, arguments: Array(chunk), metrics: metrics) { statement in
                    let key = MessageKey(chat: field(statement, 0), id: field(statement, 1))
                    guard requests[key] != nil else { return }
                    if matches[key] != nil {
                        matches[key] = .ambiguous
                    } else {
                        let row = DesktopRow(
                            type: sqlite3_column_int(statement, 2),
                            text: field(statement, 3),
                            path: field(statement, 4),
                            caption: field(statement, 5)
                        )
                        matches[key] = .unique(row)
                    }
                }
                guard ok else { return [:] }
            }
            var mediaRoot: URL?
            var resolved = [MessageKey: DesktopRecovered]()
            for (key, match) in matches {
                guard case let .unique(row) = match, let kind = requests[key] else { continue }
                if kind == "desktopText", [0, 7].contains(row.type), !row.text.isEmpty {
                    resolved[key] = .text(row.text)
                    continue
                }
                guard (kind == "desktopPhoto" && row.type == 1) || (kind == "desktopSticker" && row.type == 15),
                      !row.path.isEmpty else { continue }
                let media: URL
                if let existing = mediaRoot {
                    media = existing
                } else {
                    metrics?.mediaRootResolutions += 1
                    let resolvedRoot = desktop.appending(path: "Message/Media").resolvingSymlinksInPath()
                    mediaRoot = resolvedRoot
                    media = resolvedRoot
                }
                let file = desktop.appending(path: "Message").appending(path: row.path).standardizedFileURL.resolvingSymlinksInPath()
                guard file.pathComponents.count > media.pathComponents.count,
                      file.pathComponents.starts(with: media.pathComponents),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                resolved[key] = .media(type: row.type == 1 ? "image" : "sticker", caption: row.caption, file: file.path(percentEncoded: false))
            }
            return resolved
        } ?? [:]
        #else
        return [:]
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

    private func attachLocations(_ candidates: [(Int, MessageKey)], to rows: inout [[String: Any]], db: OpaquePointer, metrics: Metrics?) {
        var idsByChat = [String: Set<String>]()
        for (_, key) in candidates {
            idsByChat[key.chat, default: []].insert(key.id)
        }
        var locations = [MessageKey: [String: Any]]()
        for chat in idsByChat.keys.sorted() {
            guard let ids = idsByChat[chat] else { continue }
            for chunk in Self.chunks(of: ids.sorted()) {
                let sql = Self.locationBatchLookup(count: chunk.count)
                let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                    let id = field(statement, 0)
                    let latitude = sqlite3_column_double(statement, 1), longitude = sqlite3_column_double(statement, 2)
                    guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return }
                    locations[MessageKey(chat: chat, id: id)] = [
                        "latitude": latitude,
                        "longitude": longitude,
                        "name": field(statement, 3),
                        "address": field(statement, 4),
                        "live": sqlite3_column_int(statement, 5) != 0
                    ]
                }
                if !ok { return }
            }
        }
        for (index, key) in candidates {
            if let location = locations[key] {
                rows[index]["BananaLocation"] = location
            }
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
        withMessageDetails(data, names: names, metrics: nil)
    }

    func withMessageDetails(_ data: Data, names: WhatsAppNames, metrics: Metrics?) -> Data {
        guard var envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var page = envelope["data"] as? [String: Any], var rows = page["messages"] as? [[String: Any]] else { return data }
        var locationCandidates = [(Int, MessageKey)]()
        var pollCandidates = [(Int, MessageKey)]()
        for index in rows.indices {
            let row = rows[index]
            guard row["DeletedForMe"] as? Bool == false, row["Revoked"] as? Bool == false,
                  row["PayloadKind"] as? String != "viewOnce", row["BananaArchiveNotice"] == nil,
                  let chat = row["ChatJID"] as? String, let id = row["MsgID"] as? String else { continue }
            let key = MessageKey(chat: chat, id: id)
            if ["location", "live_location"].contains(row["MediaType"] as? String ?? "") {
                locationCandidates.append((index, key))
            }
            let text = row["Text"] as? String ?? ""
            if Self.mayBePoll(kind: row["PayloadKind"] as? String, text: text) {
                pollCandidates.append((index, key))
            }
        }
        guard !pollCandidates.isEmpty || !locationCandidates.isEmpty else { return data }
        return withDatabase(store.appending(path: "wacli.db"), metrics: metrics) { db in
            if !locationCandidates.isEmpty { attachLocations(locationCandidates, to: &rows, db: db, metrics: metrics) }
            func output() -> Data? {
                page["messages"] = rows
                envelope["data"] = page
                return try? JSONSerialization.data(withJSONObject: envelope)
            }
            guard !pollCandidates.isEmpty else { return output() }
            let decoder = JSONDecoder()
            var pollCandidateIDsByChat = [String: Set<String>]()
            for (_, key) in pollCandidates {
                pollCandidateIDsByChat[key.chat, default: []].insert(key.id)
            }
            var fetchedPolls = [MessageKey: PollRow]()
            var pollTitles = [MessageKey: String]()
            for chat in pollCandidateIDsByChat.keys.sorted() {
                guard let ids = pollCandidateIDsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.pollBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        let question = field(statement, 1)
                        let options = try? decoder.decode([String].self, from: Data(field(statement, 2).utf8))
                        let limit = Int(sqlite3_column_int(statement, 3))
                        fetchedPolls[key] = PollRow(question: question, options: options, limit: limit)
                        pollTitles[key] = question
                    }
                    guard ok else { return locationCandidates.isEmpty ? nil : output() }
                }
            }
            var matchedPollsByChat = [String: Set<String>]()
            var matchedPollIndices = [(Int, MessageKey, PollRow, [String])]()
            var updates = [(Int, String, String)]()
            var voteTargetCandidates = [(Int, MessageKey)]()
            for (index, key) in pollCandidates {
                if let poll = fetchedPolls[key], let options = poll.options {
                    matchedPollsByChat[key.chat, default: []].insert(key.id)
                    matchedPollIndices.append((index, key, poll, options))
                } else if let kind = rows[index]["PayloadKind"] as? String, kind.hasPrefix("pollVote:") {
                    updates.append((index, key.chat, String(kind.dropFirst(9))))
                } else {
                    voteTargetCandidates.append((index, key))
                }
            }
            var ballotStates = [MessageKey: BallotState]()
            for chat in matchedPollsByChat.keys.sorted() {
                guard let ids = matchedPollsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.ballotBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        let voter = names.key(field(statement, 1))
                        var state = ballotStates[key] ?? BallotState()
                        guard state.ballots[voter] == nil else { return }
                        let value = try? JSONSerialization.jsonObject(with: Data(field(statement, 2).utf8))
                        if let selected = value as? [String] {
                            state.ballots[voter] = selected
                        } else {
                            state.ballots[voter] = (value as? [String: Any])?["selected"] as? [String] ?? []
                            state.incomplete = true
                        }
                        ballotStates[key] = state
                    }
                    guard ok else { return locationCandidates.isEmpty ? nil : output() }
                }
            }
            var displayed = Set<MessageKey>()
            for (index, key, poll, options) in matchedPollIndices {
                let state = ballotStates[key] ?? BallotState()
                rows[index]["BananaPoll"] = [
                    "question": poll.question,
                    "options": options,
                    "limit": poll.limit,
                    "ballots": state.ballots,
                    "incomplete": state.incomplete
                ] as [String: Any]
                displayed.insert(key)
            }
            if !voteTargetCandidates.isEmpty {
                var voteIDsByChat = [String: Set<String>]()
                for (_, key) in voteTargetCandidates {
                    voteIDsByChat[key.chat, default: []].insert(key.id)
                }
                var voteTargets = [MessageKey: String]()
                for chat in voteIDsByChat.keys.sorted() {
                    guard let ids = voteIDsByChat[chat] else { continue }
                    for chunk in Self.chunks(of: ids.sorted()) {
                        let sql = Self.voteBatchLookup(count: chunk.count)
                        let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                            let key = MessageKey(chat: chat, id: field(statement, 0))
                            if voteTargets[key] == nil {
                                voteTargets[key] = field(statement, 1)
                            }
                        }
                        guard ok else { return locationCandidates.isEmpty ? nil : output() }
                    }
                }
                for (index, key) in voteTargetCandidates {
                    if let targetID = voteTargets[key] {
                        updates.append((index, key.chat, targetID))
                    }
                }
            }
            guard !displayed.isEmpty || !updates.isEmpty else { return locationCandidates.isEmpty ? nil : output() }
            var unrenderedTargetsByChat = [String: Set<String>]()
            for (_, chat, id) in updates {
                let target = MessageKey(chat: chat, id: id)
                if !displayed.contains(target), pollTitles[target] == nil {
                    unrenderedTargetsByChat[chat, default: []].insert(id)
                }
            }
            for chat in unrenderedTargetsByChat.keys.sorted() {
                guard let ids = unrenderedTargetsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.pollBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        pollTitles[key] = field(statement, 1)
                    }
                    guard ok else { return locationCandidates.isEmpty ? nil : output() }
                }
            }
            for (index, chat, id) in updates {
                let target = MessageKey(chat: chat, id: id)
                if displayed.contains(target) {
                    rows[index]["PayloadKind"] = "pollUpdateApplied"
                } else if let question = pollTitles[target] {
                    rows[index]["BananaArchiveNotice"] = "Vote updated · " + question
                    rows[index]["BananaPollTarget"] = id
                } else {
                    rows[index]["BananaArchiveNotice"] = "Vote received · Original poll unavailable"
                }
            }
            return output()
        } ?? data
    }

    private func eligibleClassificationKey(for row: [String: Any]) -> MessageKey? {
        guard row["DeletedForMe"] as? Bool == false, row["Revoked"] as? Bool == false,
              ["", "(message)"].contains(row["DisplayText"] as? String ?? ""),
              ["Text", "MediaType", "MediaCaption", "Filename", "ReactionToID"].allSatisfy({ (row[$0] as? String ?? "").isEmpty }),
              let chat = row["ChatJID"] as? String, let id = row["MsgID"] as? String else { return nil }
        return MessageKey(chat: chat, id: id)
    }

    func applying(to data: Data, owner: String?) -> Data {
        applying(to: data, owner: owner, metrics: nil)
    }

    func applying(to data: Data, owner: String?, metrics: Metrics?) -> Data {
        let database = store.appending(path: "banana-history.sqlite")
        guard FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) else { return data }
        guard var envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var page = envelope["data"] as? [String: Any], let rows = page["messages"] as? [[String: Any]] else { return data }
        var eligibleByChat = [String: Set<String>]()
        var rowKeys = [MessageKey?]()
        rowKeys.reserveCapacity(rows.count)
        for row in rows {
            let key = eligibleClassificationKey(for: row)
            rowKeys.append(key)
            if let key {
                eligibleByChat[key.chat, default: []].insert(key.id)
            }
        }
        guard !eligibleByChat.isEmpty else { return data }
        guard let classifications = withDatabase(database, metrics: metrics, { db -> [MessageKey: [String: String]]? in
            var map = [MessageKey: [String: String]]()
            for chat in eligibleByChat.keys.sorted() {
                guard let ids = eligibleByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.classificationBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        map[key, default: [:]][field(statement, 1)] = field(statement, 2)
                    }
                    guard ok else { return nil }
                }
            }
            return map
        }), !classifications.isEmpty else { return data }
        var desktopRequests = [MessageKey: String]()
        let recoverableDesktopKinds: Set<String> = ["desktopText", "desktopPhoto", "desktopSticker"]
        for (index, row) in rows.enumerated() {
            guard let key = rowKeys[index], let kinds = classifications[key], !kinds.isEmpty else { continue }
            let unclassified = WhatsAppText.unclassifiedKinds.contains(row["PayloadKind"] as? String ?? "")
            if kinds["restriction"] != nil || kinds["desktop"] == "deleted" || !unclassified ||
                kinds["appliedEdit"] != nil || kinds["desktop"]?.hasPrefix("group:") == true ||
                kinds["desktop"] == "historyNotice" || kinds["desktop"] == "notice" { continue }
            if kinds["payload"] == nil, let kind = kinds["desktop"], recoverableDesktopKinds.contains(kind) {
                desktopRequests[key] = kind
            }
        }
        let recovered = desktopContents(for: desktopRequests, owner: owner, metrics: metrics)
        let controls: Set<String> = [
            "senderKeyDistributionMessage",
            "protocolMessage:APP_STATE_SYNC_KEY_SHARE",
            "protocolMessage:HISTORY_SYNC_NOTIFICATION",
            "protocolMessage:PEER_DATA_OPERATION_REQUEST_RESPONSE_MESSAGE"
        ]
        var changed = false
        let output = rows.enumerated().compactMap { index, row -> [String: Any]? in
            guard let key = rowKeys[index], let kinds = classifications[key], !kinds.isEmpty else { return row }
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
            else if kinds["payload"] == nil, kinds["desktop"] != nil, let fields = recovered[key] {
                result.merge(fields.dictionary) { _, new in new }
            } else if let payload = kinds["payload"] {
                if controls.contains(payload) { changed = true; return nil }
                result["PayloadKind"] = payload
            } else { return row }
            changed = true
            return result
        }
        guard changed else { return data }
        page["messages"] = output
        envelope["data"] = page
        return (try? JSONSerialization.data(withJSONObject: envelope)) ?? data
    }

    func repairing(_ rows: [WhatsAppText], owner: String?, names: WhatsAppNames, metrics: Metrics? = nil) -> [WhatsAppText] {
        guard !rows.isEmpty else { return rows }
        var repaired = applyClassifications(to: rows, owner: owner, metrics: metrics)
        attachMessageDetails(to: &repaired, names: names, metrics: metrics)
        return repaired
    }

    private func applyClassifications(to rows: [WhatsAppText], owner: String?, metrics: Metrics?) -> [WhatsAppText] {
        let database = store.appending(path: "banana-history.sqlite")
        guard FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) else { return rows }
        var eligibleByChat = [String: Set<String>]()
        var rowKeys = [MessageKey?]()
        rowKeys.reserveCapacity(rows.count)
        for row in rows {
            let key = row.hasMissingPayload ? MessageKey(chat: row.ChatJID, id: row.MsgID) : nil
            rowKeys.append(key)
            if let key {
                eligibleByChat[key.chat, default: []].insert(key.id)
            }
        }
        guard !eligibleByChat.isEmpty else { return rows }
        guard let classifications = withDatabase(database, metrics: metrics, { db -> [MessageKey: [String: String]]? in
            var map = [MessageKey: [String: String]]()
            for chat in eligibleByChat.keys.sorted() {
                guard let ids = eligibleByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.classificationBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        map[key, default: [:]][field(statement, 1)] = field(statement, 2)
                    }
                    guard ok else { return nil }
                }
            }
            return map
        }), !classifications.isEmpty else { return rows }
        var desktopRequests = [MessageKey: String]()
        let recoverableDesktopKinds: Set<String> = ["desktopText", "desktopPhoto", "desktopSticker"]
        for (index, row) in rows.enumerated() {
            guard let key = rowKeys[index], let kinds = classifications[key], !kinds.isEmpty else { continue }
            let unclassified = WhatsAppText.unclassifiedKinds.contains(row.PayloadKind ?? "")
            if kinds["restriction"] != nil || kinds["desktop"] == "deleted" || !unclassified ||
                kinds["appliedEdit"] != nil || kinds["desktop"]?.hasPrefix("group:") == true ||
                kinds["desktop"] == "historyNotice" || kinds["desktop"] == "notice" { continue }
            if kinds["payload"] == nil, let kind = kinds["desktop"], recoverableDesktopKinds.contains(kind) {
                desktopRequests[key] = kind
            }
        }
        let recovered = desktopContents(for: desktopRequests, owner: owner, metrics: metrics)
        let controls: Set<String> = [
            "senderKeyDistributionMessage",
            "protocolMessage:APP_STATE_SYNC_KEY_SHARE",
            "protocolMessage:HISTORY_SYNC_NOTIFICATION",
            "protocolMessage:PEER_DATA_OPERATION_REQUEST_RESPONSE_MESSAGE"
        ]
        var output = [WhatsAppText]()
        output.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            guard let key = rowKeys[index], let kinds = classifications[key], !kinds.isEmpty else {
                output.append(row)
                continue
            }
            var result = row
            let unclassified = WhatsAppText.unclassifiedKinds.contains(row.PayloadKind ?? "")
            if let restriction = kinds["restriction"] {
                if restriction == "hidden" { continue }
                result.BananaArchiveNotice = "Open this view-once message in WhatsApp on your phone"
            } else if kinds["desktop"] == "deleted" {
                result.Revoked = true
            } else if !unclassified {
                output.append(row)
                continue
            } else if kinds["appliedEdit"] != nil {
                continue
            } else if kinds["desktop"]?.hasPrefix("group:") == true {
                result.BananaArchiveNotice = "Group update"
            } else if kinds["desktop"] == "historyNotice" {
                result.PayloadKind = "messageHistoryNotice"
            } else if kinds["desktop"] == "notice" {
                result.BananaArchiveNotice = "WhatsApp notice"
            } else if kinds["payload"] == nil, kinds["desktop"] != nil, let fields = recovered[key] {
                fields.apply(to: &result)
            } else if let payload = kinds["payload"] {
                if controls.contains(payload) { continue }
                result.PayloadKind = payload
            } else {
                output.append(row)
                continue
            }
            output.append(result)
        }
        return output
    }

    private func attachLocations(_ candidates: [(Int, MessageKey)], to rows: inout [WhatsAppText], db: OpaquePointer, metrics: Metrics?) {
        var idsByChat = [String: Set<String>]()
        for (_, key) in candidates {
            idsByChat[key.chat, default: []].insert(key.id)
        }
        var locations = [MessageKey: WhatsAppText.Location]()
        for chat in idsByChat.keys.sorted() {
            guard let ids = idsByChat[chat] else { continue }
            for chunk in Self.chunks(of: ids.sorted()) {
                let sql = Self.locationBatchLookup(count: chunk.count)
                let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                    let id = field(statement, 0)
                    let latitude = sqlite3_column_double(statement, 1), longitude = sqlite3_column_double(statement, 2)
                    guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return }
                    locations[MessageKey(chat: chat, id: id)] = WhatsAppText.Location(
                        latitude: latitude,
                        longitude: longitude,
                        name: field(statement, 3),
                        address: field(statement, 4),
                        live: sqlite3_column_int(statement, 5) != 0
                    )
                }
                if !ok { return }
            }
        }
        for (index, key) in candidates {
            if let location = locations[key] {
                rows[index].BananaLocation = location
            }
        }
    }

    private func attachMessageDetails(to rows: inout [WhatsAppText], names: WhatsAppNames, metrics: Metrics?) {
        var locationCandidates = [(Int, MessageKey)]()
        var pollCandidates = [(Int, MessageKey)]()
        for index in rows.indices {
            let row = rows[index]
            guard !row.DeletedForMe, !row.Revoked,
                  row.PayloadKind != "viewOnce", row.BananaArchiveNotice == nil else { continue }
            let key = MessageKey(chat: row.ChatJID, id: row.MsgID)
            if row.MediaType == "location" || row.MediaType == "live_location" {
                locationCandidates.append((index, key))
            }
            if Self.mayBePoll(kind: row.PayloadKind, text: row.Text) {
                pollCandidates.append((index, key))
            }
        }
        guard !pollCandidates.isEmpty || !locationCandidates.isEmpty else { return }
        _ = withDatabase(store.appending(path: "wacli.db"), metrics: metrics) { db -> Void? in
            if !locationCandidates.isEmpty { attachLocations(locationCandidates, to: &rows, db: db, metrics: metrics) }
            guard !pollCandidates.isEmpty else { return () }
            let decoder = JSONDecoder()
            var pollCandidateIDsByChat = [String: Set<String>]()
            for (_, key) in pollCandidates {
                pollCandidateIDsByChat[key.chat, default: []].insert(key.id)
            }
            var fetchedPolls = [MessageKey: PollRow]()
            var pollTitles = [MessageKey: String]()
            for chat in pollCandidateIDsByChat.keys.sorted() {
                guard let ids = pollCandidateIDsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.pollBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        let question = field(statement, 1)
                        let options = try? decoder.decode([String].self, from: Data(field(statement, 2).utf8))
                        let limit = Int(sqlite3_column_int(statement, 3))
                        fetchedPolls[key] = PollRow(question: question, options: options, limit: limit)
                        pollTitles[key] = question
                    }
                    guard ok else { return () }
                }
            }
            var matchedPollsByChat = [String: Set<String>]()
            var matchedPollIndices = [(Int, MessageKey, PollRow, [String])]()
            var updates = [(Int, String, String)]()
            var voteTargetCandidates = [(Int, MessageKey)]()
            for (index, key) in pollCandidates {
                if let poll = fetchedPolls[key], let options = poll.options {
                    matchedPollsByChat[key.chat, default: []].insert(key.id)
                    matchedPollIndices.append((index, key, poll, options))
                } else if let kind = rows[index].PayloadKind, kind.hasPrefix("pollVote:") {
                    updates.append((index, key.chat, String(kind.dropFirst(9))))
                } else {
                    voteTargetCandidates.append((index, key))
                }
            }
            var ballotStates = [MessageKey: BallotState]()
            for chat in matchedPollsByChat.keys.sorted() {
                guard let ids = matchedPollsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.ballotBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        let voter = names.key(field(statement, 1))
                        var state = ballotStates[key] ?? BallotState()
                        guard state.ballots[voter] == nil else { return }
                        let value = try? JSONSerialization.jsonObject(with: Data(field(statement, 2).utf8))
                        if let selected = value as? [String] {
                            state.ballots[voter] = selected
                        } else {
                            state.ballots[voter] = (value as? [String: Any])?["selected"] as? [String] ?? []
                            state.incomplete = true
                        }
                        ballotStates[key] = state
                    }
                    guard ok else { return () }
                }
            }
            var displayed = Set<MessageKey>()
            for (index, key, poll, options) in matchedPollIndices {
                let state = ballotStates[key] ?? BallotState()
                rows[index].BananaPoll = WhatsAppPoll(
                    question: poll.question,
                    options: options,
                    limit: poll.limit,
                    ballots: state.ballots,
                    incomplete: state.incomplete
                )
                displayed.insert(key)
            }
            if !voteTargetCandidates.isEmpty {
                var voteIDsByChat = [String: Set<String>]()
                for (_, key) in voteTargetCandidates {
                    voteIDsByChat[key.chat, default: []].insert(key.id)
                }
                var voteTargets = [MessageKey: String]()
                for chat in voteIDsByChat.keys.sorted() {
                    guard let ids = voteIDsByChat[chat] else { continue }
                    for chunk in Self.chunks(of: ids.sorted()) {
                        let sql = Self.voteBatchLookup(count: chunk.count)
                        let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                            let key = MessageKey(chat: chat, id: field(statement, 0))
                            if voteTargets[key] == nil {
                                voteTargets[key] = field(statement, 1)
                            }
                        }
                        guard ok else { return () }
                    }
                }
                for (index, key) in voteTargetCandidates {
                    if let targetID = voteTargets[key] {
                        updates.append((index, key.chat, targetID))
                    }
                }
            }
            guard !displayed.isEmpty || !updates.isEmpty else { return () }
            var unrenderedTargetsByChat = [String: Set<String>]()
            for (_, chat, id) in updates {
                let target = MessageKey(chat: chat, id: id)
                if !displayed.contains(target), pollTitles[target] == nil {
                    unrenderedTargetsByChat[chat, default: []].insert(id)
                }
            }
            for chat in unrenderedTargetsByChat.keys.sorted() {
                guard let ids = unrenderedTargetsByChat[chat] else { continue }
                for chunk in Self.chunks(of: ids.sorted()) {
                    let sql = Self.pollBatchLookup(count: chunk.count)
                    let ok = queryBatch(db, sql: sql, arguments: [chat] + Array(chunk), metrics: metrics) { statement in
                        let key = MessageKey(chat: chat, id: field(statement, 0))
                        pollTitles[key] = field(statement, 1)
                    }
                    guard ok else { return () }
                }
            }
            for (index, chat, id) in updates {
                let target = MessageKey(chat: chat, id: id)
                if displayed.contains(target) {
                    rows[index].PayloadKind = "pollUpdateApplied"
                } else if let question = pollTitles[target] {
                    rows[index].BananaArchiveNotice = "Vote updated · " + question
                    rows[index].BananaPollTarget = id
                } else {
                    rows[index].BananaArchiveNotice = "Vote received · Original poll unavailable"
                }
            }
            return ()
        }
    }
}

#endif
