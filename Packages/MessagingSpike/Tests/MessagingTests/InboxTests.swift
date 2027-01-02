@testable import BananaWhatsApp
import Foundation
import SQLite3
import Testing

@Test func inboxIncludesDirectAndGroupChats() throws {
    let rows = [("group", false), ("dm", false), ("group", true), ("newsletter", false)].enumerated().map { index, chat in
        ["jid": String(index), "name": "", "kind": chat.0, "archived": chat.1,
         "last_message_ts": "2026-12-01T12:00:00Z", "unread": false] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": rows])
    let chats = try WhatsAppInbox.chats(data)
    #expect(try WhatsAppInbox.chats(data, includingArchived: true).map(\.jid) == ["0", "1", "2"])
    #expect(chats.map(\.title) == ["Unnamed group", "Unknown contact"])
    #expect(try WhatsAppInbox.chats(Data(#"{"success":true,"data":null}"#.utf8)).isEmpty)
}

@Test func mobileChatPagesReachTheFiftyFirstChatThroughFilteredRows() throws {
    let rows = (0..<51).map { index in
        ["jid": String(index), "name": "", "kind": index == 49 ? "newsletter" : "dm", "archived": false,
         "last_message_ts": "2026-12-01T12:00:00Z", "unread": true] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": rows])
    let first = try WhatsAppInbox.chatPage(data, limit: 50)
    #expect(first.chats.count == 49)
    #expect(first.hasMore)
    let second = try WhatsAppInbox.chatPage(data, limit: 100)
    #expect(second.chats.last?.jid == "50")
    #expect(!second.hasMore)
}

@Test func unchangedChatPagesKeepTheTailWithoutPollingTheWholeArchive() async throws {
    var reads: [Int] = []
    var rows = (0..<2_000).map { index in
        ["jid": String(index), "name": "", "kind": "dm", "archived": false,
         "last_message_ts": "2026-12-01T12:00:00Z", "unread": false] as [String: Any]
    }
    func fetch(_ count: Int) throws -> Data {
        reads.append(count)
        return try JSONSerialization.data(withJSONObject: ["success": true, "data": Array(rows.prefix(count))])
    }
    let full = try WhatsAppInbox.chatPage(fetch(2_001), limit: 2_000)
    func poll(_ limit: Int) async throws -> [WhatsAppChat] {
        try await WhatsAppInbox.refreshChatPage(requested: 2_000, limit: limit,
                                               previous: full.chats, hasMore: full.hasMore, fetch: fetch).chats
    }
    let unchanged = try await poll(50)
    #expect(unchanged == full.chats)
    #expect(reads == [2_001, 51])
    rows[1_999]["unread"] = true
    let periodic = try await poll(2_000)
    #expect(periodic.last?.unread == true)
    rows[0]["unread"] = true
    let changed = try await poll(50)
    #expect(changed.first?.unread == true)
    #expect(changed.last?.unread == true)
    #expect(reads == [2_001, 51, 2_001, 51, 2_001])
    rows.removeLast(1_990)
    let shortened = try await poll(50)
    #expect(shortened.count == 10)
}

@Test func directInboxRechecksContactsAfterOneMinuteOrAChangeToOwnerOrIdentities() {
    let now = ContinuousClock.now
    let identities = Set((1...2_000).map { "\($0)@lid" })
    let checked = WhatsAppInbox.ContactRefresh(owner: "one", identities: identities, checkedAt: now, expandedAt: now)
    let polls = stride(from: 3, to: 60, by: 3)
    let lookups = polls.filter { !checked.covers(owner: "one", identities: identities, at: now + .seconds($0)) }
    #expect(lookups.isEmpty)
    let limits = polls.map { checked.pollLimit(owner: "one", requested: 2_000, limit: 50, at: now + .seconds($0)) }
    #expect(limits == Array(repeating: 50, count: 19))
    #expect(checked.pollLimit(owner: "one", requested: 2_000, limit: 50, at: now + .seconds(60)) == 2_000)
    #expect(checked.pollLimit(owner: "two", requested: 2_000, limit: 50, at: now + .seconds(3)) == 2_000)
    #expect(checked.pollLimit(owner: "one", requested: 2_100, limit: 2_100, at: now + .seconds(3)) == 2_100)
    #expect(!checked.covers(owner: "one", identities: identities, at: now + .seconds(60)))
    #expect(!checked.covers(owner: "two", identities: identities, at: now + .seconds(3)))
    #expect(!checked.covers(owner: "one", identities: identities.union(["new@lid"]), at: now + .seconds(3)))
    #expect(checked.covers(owner: "one", identities: ["1@lid"], at: now + .seconds(3)))
}

@Test func unchangedReaderPollsSkipRepeatedWorkAndRefreshChangedReceipts() throws {
    let now = ContinuousClock.now
    let repair = isolatedRepair(store: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let owner = "100@s.whatsapp.net", chat = "2@g.us"
    var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 75, anchor: nil)
    var resolutions = 0
    var directory = WhatsAppNames()
    try directory.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
    func data(_ text: String, receipt: Int = 0, media: String = "") throws -> Data {
        let row: [String: Any] = ["ChatJID": chat, "MsgID": "one", "SenderName": "Noor", "SenderJID": owner,
                                  "FromMe": true, "Revoked": false, "DeletedForMe": false, "Text": text,
                                  "DisplayText": text, "MediaType": media, "ReadBy": receipt]
        return try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row]]], options: .sortedKeys)
    }
    func poll(_ data: Data, seconds: Int, resolved: Bool = true) throws -> WhatsAppInbox.Timeline? {
        try reader.update(data, names: directory, repair: repair, at: now + .seconds(seconds)) { _, _ in
            resolutions += 1
            return resolved
        }
    }
    let first = try data("Hello")
    #expect(try poll(first, seconds: 0)?.messages.first?.ReadBy == 0)
    let repeats = stride(from: 3, to: 60, by: 3)
    for tick in repeats { #expect(try poll(first, seconds: tick) == nil) }
    #expect(Array(repeats).count == 19)
    #expect(resolutions == 1)
    #expect(try poll(first, seconds: 60) != nil)
    #expect(try poll(data("Hello", receipt: 1), seconds: 61)?.messages.first?.ReadBy == 1)
    #expect(try poll(data("Edited"), seconds: 62)?.messages.first?.Text == "Edited")
    try directory.replaceGroups(Data(#"{"success":true,"data":[{"JID":"2@g.us","Name":"Plan"}]}"#.utf8))
    #expect(try poll(data("Edited"), seconds: 63) != nil)
    #expect(try poll(first, seconds: 64, resolved: false) != nil)
    #expect(try poll(first, seconds: 65) != nil)
    reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 75, anchor: nil)
    #expect(try poll(first, seconds: 66) != nil)
    for repairable in try [data("Poll: Check"), data("Poll vote"), data(""), data("Pin", media: "location")] {
        #expect(try poll(repairable, seconds: 67) != nil)
        #expect(try poll(repairable, seconds: 68) == nil)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private func isolatedRepair(store: URL, onDatabaseOpen: (@Sendable () -> Void)? = nil) -> WhatsAppHistoryRepair {
    #if os(macOS)
    WhatsAppHistoryRepair(store: store, desktop: store, onDatabaseOpen: onDatabaseOpen)
    #else
    WhatsAppHistoryRepair(store: store, onDatabaseOpen: onDatabaseOpen)
    #endif
}

private func executeSQLite(_ file: URL, _ sql: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(file.path(percentEncoded: false), &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

@Test func repairablePagesCacheForSixtySecondsAndRefreshOnRepairDatabaseWrites() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let wacli = store.appending(path: "wacli.db")
    let history = store.appending(path: "banana-history.sqlite")
    try executeSQLite(wacli, """
    PRAGMA journal_mode=WAL;
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    INSERT INTO polls VALUES('2@g.us','poll-1','When?','["Today","Tomorrow"]',0);
    INSERT INTO message_locations VALUES('2@g.us','loc-1',51,-1,'Cafe','',0);
    """)
    try executeSQLite(history, """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    """)
    let dbOpens = LockedCounter()
    let repair = isolatedRepair(store: store, onDatabaseOpen: { dbOpens.increment() })
    let now = ContinuousClock.now
    let owner = "100@s.whatsapp.net", chat = "2@g.us"
    var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 75, anchor: nil)
    var directory = WhatsAppNames()
    try directory.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
    let rows: [[String: Any]] = [
        ["ChatJID": chat, "MsgID": "poll-1", "SenderName": "Noor", "SenderJID": owner, "FromMe": true,
         "Revoked": false, "DeletedForMe": false, "Text": "Poll: When?", "DisplayText": "Poll: When?", "MediaType": ""],
        ["ChatJID": chat, "MsgID": "loc-1", "SenderName": "Noor", "SenderJID": owner, "FromMe": true,
         "Revoked": false, "DeletedForMe": false, "Text": "", "DisplayText": "", "MediaType": "location"],
        ["ChatJID": chat, "MsgID": "stub-1", "SenderName": "Noor", "SenderJID": owner, "FromMe": false,
         "Revoked": false, "DeletedForMe": false, "Text": "", "DisplayText": "(message)", "MediaType": ""],
    ]
    let payload = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]], options: .sortedKeys)
    var resolutions = 0
    func poll(seconds: Int) throws -> WhatsAppInbox.Timeline? {
        try reader.update(payload, names: directory, repair: repair, at: now + .seconds(seconds)) { _, _ in
            resolutions += 1
            return true
        }
    }
    let initial = try #require(try poll(seconds: 0))
    #expect(initial.messages.first { $0.id == "poll-1" }?.BananaPoll?.count(for: "Today") == 0)
    #expect(initial.messages.first { $0.id == "loc-1" }?.BananaLocation?.name == "Cafe")
    #expect(!initial.messages.contains { $0.id == "stub-1" })
    #expect(resolutions == 1)
    #expect(dbOpens.value == 2)
    for tick in stride(from: 3, to: 60, by: 3) {
        #expect(try poll(seconds: tick) == nil)
    }
    #expect(resolutions == 1)
    #expect(dbOpens.value == 2)

    try executeSQLite(wacli, "INSERT INTO poll_votes VALUES('2@g.us','poll-1','3@lid','vote-1',1,'[\"Today\"]')")
    let afterVote = try #require(try poll(seconds: 58))
    #expect(afterVote.messages.first { $0.id == "poll-1" }?.BananaPoll?.count(for: "Today") == 1)
    #expect(try poll(seconds: 59) == nil)

    try executeSQLite(wacli, "UPDATE polls SET question='Soon?' WHERE chat_jid='2@g.us' AND msg_id='poll-1'")
    let afterPollUpdate = try #require(try poll(seconds: 60))
    #expect(afterPollUpdate.messages.first { $0.id == "poll-1" }?.BananaPoll?.question == "Soon?")

    try executeSQLite(wacli, "UPDATE message_locations SET name='Park' WHERE chat_jid='2@g.us' AND msg_id='loc-1'")
    let afterLocationUpdate = try #require(try poll(seconds: 61))
    #expect(afterLocationUpdate.messages.first { $0.id == "loc-1" }?.BananaLocation?.name == "Park")

    try executeSQLite(wacli, "INSERT INTO message_payload_purges VALUES('2@g.us','loc-1')")
    let afterPurge = try #require(try poll(seconds: 62))
    #expect(afterPurge.messages.first { $0.id == "loc-1" }?.BananaLocation == nil)

    try executeSQLite(history, "INSERT INTO history_classification VALUES('2@g.us','stub-1','payload','invoiceMessage')")
    let afterClassification = try #require(try poll(seconds: 63))
    #expect(afterClassification.messages.first { $0.id == "stub-1" }?.body == "Shared invoice")
    #expect(try poll(seconds: 64) == nil)
}

@Test func repairFingerprintTracksUncheckpointedWritesWhileAnotherConnectionIsOpen() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let file = store.appending(path: "wacli.db")
    let repair = isolatedRepair(store: store)
    var writer: OpaquePointer?
    defer { sqlite3_close(writer) }
    try #require(sqlite3_open(file.path(percentEncoded: false), &writer) == SQLITE_OK)
    try #require(sqlite3_exec(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE polls(question TEXT);", nil, nil, nil) == SQLITE_OK)
    let initial = try #require(repair.fingerprint())
    try executeSQLite(file, "SELECT question FROM polls")
    #expect(repair.fingerprint() == initial)
    try #require(sqlite3_exec(writer, "INSERT INTO polls VALUES ('When?')", nil, nil, nil) == SQLITE_OK)
    let changed = try #require(repair.fingerprint())
    #expect(changed != initial)
    #expect(repair.fingerprint() == changed)
}

@Test func historyReaderInvalidatesOnUnresolvedOversizeExpiredChangedAndUnreadableRepairStore() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let repair = isolatedRepair(store: store)
    let now = ContinuousClock.now
    let owner = "100@s.whatsapp.net", chat = "2@g.us"
    var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 75, anchor: nil)
    var directory = WhatsAppNames()
    try directory.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
    func payload(_ text: String) throws -> Data {
        let row: [String: Any] = ["ChatJID": chat, "MsgID": "m1", "SenderName": "Noor", "SenderJID": owner,
                                  "FromMe": true, "Revoked": false, "DeletedForMe": false, "Text": text,
                                  "DisplayText": text, "MediaType": ""]
        return try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row]]], options: .sortedKeys)
    }
    let pollData = try payload("Poll: Lunch?")
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now) { _, _ in false } != nil)
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now + .seconds(3)) { _, _ in true } != nil)
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now + .seconds(6)) { _, _ in true } == nil)
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now + .seconds(63)) { _, _ in true } != nil)

    let changedData = try payload("Poll: Dinner?")
    #expect(try reader.update(changedData, names: directory, repair: repair, at: now + .seconds(66)) { _, _ in true } != nil)
    try directory.replaceGroups(Data(#"{"success":true,"data":[{"JID":"2@g.us","Name":"Team"}]}"#.utf8))
    #expect(try reader.update(changedData, names: directory, repair: repair, at: now + .seconds(69)) { _, _ in true } != nil)

    let oversize = try payload("Poll: " + String(repeating: "a", count: 1_048_576))
    #expect(oversize.count > 1_048_576)
    #expect(try reader.update(oversize, names: directory, repair: repair, at: now + .seconds(72)) { _, _ in true } != nil)
    #expect(try reader.update(oversize, names: directory, repair: repair, at: now + .seconds(75)) { _, _ in true } != nil)

    let blockedSidecar = store.appending(path: "wacli.db-wal")
    try FileManager.default.createDirectory(at: blockedSidecar, withIntermediateDirectories: true)
    #expect(repair.fingerprint() == nil)
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now + .seconds(78)) { _, _ in true } != nil)
    #expect(try reader.update(pollData, names: directory, repair: repair, at: now + .seconds(81)) { _, _ in true } != nil)

    let plain = try payload("Hello")
    #expect(try reader.update(plain, names: directory, repair: repair, at: now + .seconds(84)) { _, _ in true } != nil)
    #expect(try reader.update(plain, names: directory, repair: repair, at: now + .seconds(87)) { _, _ in true } == nil)
}

@Test func macHubArchivePollsReuseReaderAndCachedTimelineWithoutRepeatedWork() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    try executeSQLite(store.appending(path: "wacli.db"), """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    INSERT INTO polls VALUES('2@g.us','poll-1','When?','["Today","Tomorrow"]',0);
    """)
    let dbOpens = LockedCounter()
    let repair = isolatedRepair(store: store, onDatabaseOpen: { dbOpens.increment() })
    let now = ContinuousClock.now
    let owner = "100@s.whatsapp.net", chat = "2@g.us"
    var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 75, anchor: nil)
    var directory = WhatsAppNames()
    try directory.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
    let row: [String: Any] = ["ChatJID": chat, "MsgID": "poll-1", "SenderName": "Noor", "SenderJID": owner,
                              "FromMe": true, "Revoked": false, "DeletedForMe": false, "Text": "Poll: When?",
                              "DisplayText": "Poll: When?", "MediaType": ""]
    let payload = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row]]], options: .sortedKeys)
    var resolutions = 0
    for tick in stride(from: 0, to: 60, by: 8) {
        let updated = try reader.update(payload, names: directory, repair: repair, at: now + .seconds(tick)) { _, _ in
            resolutions += 1
            return true
        }
        let held = try #require(updated ?? reader.cachedTimeline)
        #expect(held.messages.first?.BananaPoll?.question == "When?")
    }
    #expect(resolutions == 1)
    #expect(dbOpens.value == 1)
    let refreshed = try reader.update(payload, names: directory, repair: repair, at: now + .seconds(64)) { _, _ in
        resolutions += 1
        return true
    }
    #expect(refreshed?.messages.first?.BananaPoll?.question == "When?")
    #expect(resolutions == 2)
    #expect(dbOpens.value == 2)
}

@Test func benchmarkTwentyPollsOnHundredMessagePollPageReducesFullRunsFromTwentyToOne() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    try executeSQLite(store.appending(path: "wacli.db"), """
    PRAGMA journal_mode=WAL;
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    INSERT INTO polls VALUES('2@g.us','poll-0','Lunch?','["Tacos","Soup"]',0);
    INSERT INTO poll_votes VALUES('2@g.us','poll-0','3@lid','vote-1',1,'["Tacos"]');
    """)
    let now = ContinuousClock.now
    let owner = "100@s.whatsapp.net", chat = "2@g.us"
    var directory = WhatsAppNames()
    try directory.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
    var rows: [[String: Any]] = [
        ["ChatJID": chat, "MsgID": "poll-0", "SenderName": "Noor", "SenderJID": owner, "FromMe": true,
         "Revoked": false, "DeletedForMe": false, "Text": "Poll: Lunch?", "DisplayText": "Poll: Lunch?", "MediaType": ""]
    ]
    for index in 1..<100 {
        rows.append([
            "ChatJID": chat, "MsgID": "msg-\(index)", "SenderName": "Noor", "SenderJID": owner, "FromMe": index % 2 == 0,
            "Revoked": false, "DeletedForMe": false, "Text": "Message \(index)", "DisplayText": "Message \(index)", "MediaType": ""
        ])
    }
    let payload = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]], options: .sortedKeys)
    let ticks = Array(stride(from: 0, to: 60, by: 3))
    #expect(ticks.count == 20)

    let uncachedOpens = LockedCounter()
    let uncachedRepair = isolatedRepair(store: store, onDatabaseOpen: { uncachedOpens.increment() })
    var uncachedResolutions = 0
    let uncachedStart = ContinuousClock.now
    for tick in ticks {
        var freshReader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 100, anchor: nil)
        let timeline = try freshReader.update(payload, names: directory, repair: uncachedRepair, at: now + .seconds(tick)) { _, _ in
            uncachedResolutions += 1
            return true
        }
        #expect(timeline?.messages.count == 100)
    }
    let uncachedElapsed = uncachedStart.duration(to: .now)

    let cachedOpens = LockedCounter()
    let cachedRepair = isolatedRepair(store: store, onDatabaseOpen: { cachedOpens.increment() })
    var cachedReader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat, limit: 100, anchor: nil)
    var cachedResolutions = 0
    var freshUpdates = 0
    let cachedStart = ContinuousClock.now
    for tick in ticks {
        let timeline = try cachedReader.update(payload, names: directory, repair: cachedRepair, at: now + .seconds(tick)) { _, _ in
            cachedResolutions += 1
            return true
        }
        if let timeline {
            #expect(timeline.messages.count == 100)
            freshUpdates += 1
        }
    }
    let cachedElapsed = cachedStart.duration(to: .now)

    #expect(uncachedResolutions == 20)
    #expect(uncachedOpens.value == 20)
    #expect(cachedResolutions == 1)
    #expect(cachedOpens.value == 1)
    #expect(freshUpdates == 1)
    #expect(cachedElapsed < uncachedElapsed)
}

@Test func readAcknowledgementFollowsAcceptanceAndRetriesOnlyWhileNeeded() {
    let now = ContinuousClock.now
    var boundary = WhatsAppInbox.ReadBoundary()
    func begin(_ id: String, at instant: ContinuousClock.Instant) -> Bool { boundary.begin(id, at: instant) }
    #expect(begin("first", at: now))
    #expect(!begin("first", at: now))
    boundary.finish("first", accepted: false, at: now)
    #expect(!begin("first", at: now + .seconds(3)))
    #expect(begin("first", at: now + .seconds(15)))
    boundary.finish("first", accepted: true, at: now + .seconds(15))
    #expect(!begin("first", at: now + .seconds(18)))
    #expect(begin("second", at: now + .seconds(18)))
    boundary.finish("second", accepted: false, at: now + .seconds(18))
    #expect(begin("newest", at: now + .seconds(19)))
}

@Test func aReaderHoldsTheLatestMessageUntilThePersonScrollsAway() {
    var hold = WhatsAppInbox.ReadingHold(anchor: nil)
    #expect(hold.target == .latest)
    hold.userStopped(atLatest: false)
    #expect(hold.target == .latest)
    hold.userMoved()
    #expect(hold.target == nil)
    hold.userStopped(atLatest: false)
    #expect(hold.target == nil)
    hold.userStopped(atLatest: true)
    #expect(hold.target == .latest)
}

@Test func aReaderOpenedAtAMessageHoldsItUntilThePersonScrollsOrAsksForTheLatest() {
    var hold = WhatsAppInbox.ReadingHold(anchor: "found")
    #expect(hold.target == .message("found"))
    hold.userStopped(atLatest: true)
    #expect(hold.target == .message("found"))
    hold.show(anchor: nil)
    #expect(hold.target == .latest)
    hold.show(anchor: "other")
    hold.userMoved()
    hold.userStopped(atLatest: false)
    #expect(hold.target == nil)
}

@Test func earlierMessagesKeepTheFirstShownMessageInPlace() {
    var hold = WhatsAppInbox.ReadingHold(anchor: nil)
    hold.userMoved()
    hold.keepAtTop(nil)
    #expect(hold.target == nil)
    hold.keepAtTop("first")
    #expect(hold.target == .top("first"))
    hold.userStopped(atLatest: false)
    #expect(hold.target == .top("first"))
}

@Test func aTopUpAddsMessagesAboveTheLatestWithoutChangingIt() throws {
    func row(_ id: String, minute: Int) -> [String: Any] {
        ["ChatJID": "1@g.us", "MsgID": id, "SenderName": "Noor Haddad", "SenderJID": "15550100101@s.whatsapp.net",
         "FromMe": false, "Text": id, "DisplayText": id, "MediaType": "", "Revoked": false, "DeletedForMe": false,
         "Timestamp": String(format: "2026-12-16T07:%02d:00Z", minute)]
    }
    func timeline(_ rows: [[String: Any]]) throws -> WhatsAppInbox.Timeline {
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": Array(rows.reversed())]])
        return WhatsAppInbox.timeline(records: try WhatsAppInbox.records(data), cursor: nil, in: "1@g.us", names: WhatsAppNames())
    }
    let held = try timeline([row("a", minute: 1), row("d", minute: 4)])
    let fetched = try timeline([row("b", minute: 2), row("c", minute: 3), row("d", minute: 4)])
    let merged = WhatsAppInbox.merged(archive: held, live: fetched, complete: false)
    #expect(held.messages.map(\.id) == ["a", "d"])
    #expect(merged.messages.map(\.id) == ["a", "b", "c", "d"])
}

@Test func transcriptIsOrderedAndScoped() throws {
    let rows = ["new", "deleted", "foreign", "old"].map {
        ["ChatJID": $0 == "foreign" ? "other" : "selected", "MsgID": $0, "SenderName": "",
         "SenderJID": "sender", "FromMe": false, "Text": $0, "DisplayText": "", "MediaType": "",
         "DeletedForMe": $0 == "deleted", "Revoked": $0 == "old"] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let texts = try WhatsAppInbox.messages(data, in: "selected")
    #expect(texts.map(\.body) == ["Message deleted", "new"])
}

@Test func readBoundaryRequiresAReadableIncomingMessage() throws {
    let kinds = ["inbound", "outgoing", "revoked", "deleted", "reaction", "pending"]
    let rows = kinds.map { kind in
        ["ChatJID": "1@g.us", "MsgID": kind, "SenderName": "", "SenderJID": "1@lid",
         "FromMe": kind == "outgoing", "Text": "", "DisplayText": kind == "pending" ? "(message)" : "Hello",
         "MediaType": "", "ReactionToID": kind == "reaction" ? "inbound" : "",
         "DeletedForMe": kind == "deleted", "Revoked": kind == "revoked"] as [String: Any]
    }
    let page = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    #expect(try WhatsAppInbox.records(page).filter(\.isInboundReadBoundary).map(\.id) == ["inbound"])
}

@Test func replyRequiresProviderAcknowledgementForExactThread() throws {
    for (sent, destination, id, accepted) in [(true, "group", "msg", true), (true, "other", "msg", false),
                                               (true, "group", "", false), (false, "group", "msg", false)] {
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["sent": sent, "to": destination, "id": id]])
        #expect(try WhatsAppInbox.accepted(data, in: "group") == accepted)
    }
}

@Test func longContainerPathsRetainTheSameStoreWithinUnixSocketLimit() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let directory = root.appending(path: String(repeating: "a", count: 110))
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try WhatsAppModule.socketStore(directory)
    #expect(store.appending(path: ".send.sock").path(percentEncoded: false).utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path))
    try Data("fixture".utf8).write(to: store.appending(path: "marker"))
    #expect(try Data(contentsOf: directory.appending(path: "marker")) == Data("fixture".utf8))
}

@Test func previewsKeepTheNewestVisibleMessagePerChat() throws {
    let rows = [("first", "removed", true), ("first", "latest", false), ("second", "hello", false), ("first", "older", false)]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": [
        "messages": rows.map { chat, body, deleted in
            ["ChatJID": chat, "MsgID": body, "SenderName": "Noor", "SenderJID": "sender", "FromMe": false,
             "Text": body, "DisplayText": "", "MediaType": "", "DeletedForMe": deleted, "Revoked": false] as [String: Any]
        }, "page": ["next_cursor": "next"]
    ]])
    let records = try WhatsAppInbox.records(data)
    let previews = WhatsAppInbox.previews(records, names: .init())
    #expect(previews.mapValues(\.text) == ["first": "Noor: latest", "second": "Noor: hello"])
    #expect(try WhatsAppInbox.previews(data) == previews)
    #expect(try WhatsAppInbox.cursor(data) == "next")
}

@MainActor @Test func uncertainSendSurvivesReopenAndNewerDraftSurvivesAcknowledgement() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reply = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)
    defaults.set("Original", forKey: reply.draftKey)
    #expect(reply.begin())
    #expect(reply.pendingActionKind == .send)
    let restored = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)
    #expect(!restored.begin())
    #expect(restored.pendingActionKind == .send)
    #expect(defaults.string(forKey: restored.draftKey) == "Original")
    #expect(WhatsAppReply(account: "two", jid: "123@g.us", defaults: defaults).begin())
    defaults.set("Revision", forKey: reply.draftKey)
    #expect(!restored.accepted(text: "Original"))
    #expect(restored.pendingActionKind == nil)
    #expect(defaults.string(forKey: reply.draftKey) == "Revision")
    #expect(reply.begin())
    #expect(reply.accepted(text: "Revision"))
    #expect(defaults.object(forKey: reply.draftKey) == nil)
    #expect(defaults.object(forKey: reply.pendingActionKey) == nil)
}

@MainActor @Test func checkingAnOlderActionCannotUnlockADifferentPendingWrite() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reply = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)
    #expect(reply.begin(.poll))
    reply.clearCheckedAction(.send)
    #expect(reply.pendingActionKind == .poll)
    #expect(!reply.begin(.poll))
    reply.clearCheckedAction(.poll)
    #expect(reply.pendingActionKind == nil)
}

@MainActor @Test func unconfirmedActionKindPersistsClearAndSupportsLegacyPendingFlag() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reply = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)

    defaults.set(true, forKey: reply.pendingKey)
    #expect(reply.pendingActionKind == .send)
    reply.clearPending()
    #expect(reply.pendingActionKind == nil)
    #expect(!defaults.bool(forKey: reply.pendingKey))
    #expect(defaults.object(forKey: reply.pendingActionKey) == nil)

    for kind in WhatsAppReply.ActionKind.allCases {
        #expect(reply.begin(kind))
        #expect(reply.pendingActionKind == kind)
        #expect(!kind.unconfirmedBannerMessage.isEmpty)
        #expect(!kind.unlockButtonTitle.isEmpty)
        #expect(!reply.begin(.send))
        reply.clearPending()
        #expect(reply.pendingActionKind == nil)
    }

    #expect(WhatsAppAction.send("123@g.us", "Hi").confirmationKind == .send)
    #expect(WhatsAppAction.edit(chat: "123@g.us", message: "m1", text: "Edited").confirmationKind == .edit)
    #expect(WhatsAppAction.forward(chat: "123@g.us", message: "m1", to: "456@s.whatsapp.net").confirmationKind == .forward)
    #expect(WhatsAppAction.timer(chat: "123@g.us", seconds: 86400).confirmationKind == .timer)
    #expect(WhatsAppAction.createPoll(chat: "123@g.us", question: "Lunch?", options: ["A", "B"], multiple: false).confirmationKind == .poll)
    #expect(WhatsAppAction.respond(chat: "123@g.us", message: "m1", action: .addOption, value: "C").confirmationKind == .addOption)
    #expect(WhatsAppAction.revoke(chat: "123@g.us", message: "m1").confirmationKind == .delete)
    #expect(WhatsAppAction.respond(chat: "123@g.us", message: "m1", action: .eventResponse, value: "GOING").confirmationKind == .cardAction)
    #expect(WhatsAppAction.select(chat: "123@g.us", message: "m1", type: "quick_reply", option: "yes").confirmationKind == .cardAction)
}

@Test func accountFilterDistinguishesAllMailFromMixedMessages() {
    for linked in [true, false] {
        #expect(MessagesAccountScope.email.showsMailList(whatsAppLinked: linked))
        #expect(!MessagesAccountScope.whatsApp.showsMailList(whatsAppLinked: linked))
    }
    #expect(!MessagesAccountScope.all.showsMailList(whatsAppLinked: true))
    #expect(MessagesAccountScope.all.showsMailList(whatsAppLinked: false))
    #expect(MessagesAccountScope.email.title(email: nil) == "Email")
    #expect(MessagesAccountScope.email.title(email: "Work") == "Work")
    #expect(MessagesAccountScope.all.title(email: "Work") == "All accounts")
    #expect(MessagesAccountScope.whatsApp.title(email: "Work") == "WhatsApp")
}

@Test func whatsAppNamesUseVerifiedIdentitiesAndPreserveDestinations() throws {
    var names = WhatsAppNames()
    try names.replaceContacts(Data(#"{"success":true,"data":[{"jid":"123@s.whatsapp.net","alias":"Noor","system_name":"","name":"123@lid"}]}"#.utf8))
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"123@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    #expect(names.person("456@lid", suggested: "456@lid") == "Noor")
    #expect(names.person("999@lid", suggested: "999") == "Unknown contact")
    #expect(names.person("234@s.whatsapp.net", suggested: "") == "+234")
    #expect(names.person("999@lid", suggested: "Noor Haddad") == "Noor Haddad")
    #expect(names.key("999@lid") == "999@lid")
}

@Test func reactionsApplyPerAuthorAcrossPagesAndThreads() throws {
    func event(_ id: String, _ who: String, _ emoji: String, _ chat: String = "123@g.us") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "SenderName": "Noor", "SenderJID": who, "FromMe": false,
         "Text": "", "DisplayText": "preview", "MediaType": "", "ReactionToID": "original",
         "ReactionEmoji": emoji, "DeletedForMe": false, "Revoked": false]
    }
    func page(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    }
    let recent = try WhatsAppInbox.timeline(page([event("4", "a", ""), event("3", "b", "❤️"),
                                                  event("2", "a", "👍"), event("other", "c", "😂", "456@g.us")]),
                                            in: "123@g.us", names: .init())
    #expect(recent.messages.isEmpty)
    var original = event("original", "a", "")
    original["ReactionToID"] = ""
    let earlier = try WhatsAppInbox.timeline(page([event("1", "b", "😂"), original]),
        in: "123@g.us", names: .init(), newer: recent.reactions)
    #expect(earlier.messages.map(\.id) == ["original"])
    #expect(earlier.reactions["original"] == ["a": "", "b": "❤️"])
}

@Test func reactionAcknowledgementMatchesThreadTargetAndEmoji() throws {
    let data = Data(#"{"success":true,"data":{"sent":true,"to":"123@g.us","id":"event","target":"original","reaction":"👍"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedReaction(data, in: "123@g.us", target: "original", emoji: "👍"))
    #expect(try !WhatsAppInbox.acceptedReaction(data, in: "123@g.us", target: "another", emoji: "👍"))
    #expect(try !WhatsAppInbox.acceptedReaction(data, in: "123@g.us", target: "original", emoji: ""))
}

@Test func repliesSeparateQuotedContextFromAuthoredText() throws {
    func row(_ id: String, _ text: String, _ display: String, target: String = "") -> [String: Any] {
        ["ChatJID": "123@g.us", "SenderJID": id == "original" ? "" : "456@lid", "SenderName": "Noor", "FromMe": id == "original",
         "MsgID": id, "Text": text, "DisplayText": display, "MediaType": "", "quoted_msg_id": target,
         "Revoked": false, "DeletedForMe": false]
    }
    var deleted = row("deleted", "private", "private")
    deleted["DeletedForMe"] = true
    var photo = row("photo", "", "> First\nsecond\nSent photo", target: "missing")
    photo["MediaType"] = "image"
    photo["MediaCaption"] = "New caption"
    let rows = [row("reply", "Yes\nTomorrow", "> First\nsecond\nYes\nTomorrow", target: "original"),
                row("literal", "> Plain\ntext", "> Plain\ntext"), row("original", "First\nsecond", "First\nsecond"),
                photo, deleted, row("removed", "OK", "> private\nOK", target: "deleted")]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let timeline = try WhatsAppInbox.timeline(data, in: "123@g.us", names: .init())
    #expect(timeline.quotes["reply"]?.author == "You")
    #expect(timeline.quotes["reply"]?.excerpt == "First\nsecond")
    #expect(timeline.messages.first { $0.id == "reply" }?.body == "Yes\nTomorrow")
    #expect(timeline.quotes["literal"] == nil)
    #expect(timeline.messages.first { $0.id == "literal" }?.body == "> Plain\ntext")
    #expect(timeline.messages.first { $0.id == "photo" }?.body == "New caption")
    #expect(timeline.quotes["photo"]?.excerpt == "First\nsecond")
    #expect(timeline.quotes["removed"]?.excerpt == "Message deleted")
    #expect(try WhatsAppInbox.previews(data)["123@g.us"]?.text == "Noor: Yes\nTomorrow")
}

@Test func connectorPlaceholdersPreserveAvailableContentAndLiteralMessages() throws {
    func row(_ id: String, text: String = "", fields: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["ChatJID": "123@s.whatsapp.net", "MsgID": id, "SenderName": "", "SenderJID": "",
                                   "FromMe": false, "Text": text, "DisplayText": "(message)", "MediaType": "",
                                   "DeletedForMe": false, "Revoked": false]
        return base.merging(fields) { _, override in override }
    }
    let rows = [row("missing"), row("text", text: "Original text"), row("literal", text: "(message)"),
                row("caption", fields: ["MediaCaption": "Map"]), row("file", fields: ["Filename": "map.pdf"]),
                row("photo", fields: ["MediaType": "image"]), row("revoked", fields: ["Revoked": true]),
                row("reply", fields: ["DisplayText": "> (message)\n(message)", "quoted_msg_id": "text"])]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let page = try WhatsAppInbox.timeline(data, in: "123@s.whatsapp.net", names: .init())
    let byID = Dictionary(uniqueKeysWithValues: page.messages.map { ($0.id, $0) })
    #expect(byID["missing"] == nil)
    #expect(byID["reply"]?.body == "Message content missing from Banana’s history")
    #expect(byID["literal"]?.body == "(message)")
    #expect(byID["caption"]?.body == "Map")
    #expect(byID["file"]?.body == "map.pdf")
    #expect(byID["photo"]?.body == "Image")
    #expect(byID["revoked"]?.body == "Message deleted")
    #expect(byID["reply"]?.content == nil)
    #expect(page.quotes["reply"]?.excerpt == "Original text")
    #expect(try WhatsAppInbox.previews(data)["123@s.whatsapp.net"]?.text == "Original text")
}

@Test func photoRecordsKeepTheirOwnCaptionsIDsAndVisibility() throws {
    func row(_ id: String, _ text: String, media: String = "", caption: String = "", revoked: Bool = false, deleted: Bool = false) -> [String: Any] {
        ["ChatJID": "1@g.us", "MsgID": id, "SenderJID": "2@lid", "SenderName": "", "FromMe": false,
         "Text": text, "DisplayText": text, "MediaType": media, "MediaCaption": caption, "Revoked": revoked, "DeletedForMe": deleted]
    }
    let rows = [row("second", "Sent image", media: "image", caption: "Second caption"), row("first", "Sent image", media: "image"),
                row("album", "[Album: 2 images]"), row("removed", "Sent image", media: "image", revoked: true),
                row("local-delete", "Sent image", media: "image", deleted: true), row("literal", "[Album: text images]")]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let visible = try WhatsAppInbox.timeline(data, in: "1@g.us", names: .init()).messages
    #expect(visible.filter(\.isPhoto).map(\.id) == ["first", "second"])
    #expect(visible.compactMap(\.albumPhotoCount) == [2])
    #expect(visible.last?.content == "Second caption")
    let items = WhatsAppInbox.chatItems(visible, names: .init())
    #expect(items.map(\.id) == ["literal", "removed", "album"])
    #expect(items.last?.photos.map(\.id) == ["first", "second"])
    let album = try #require(visible.first { $0.id == "album" })
    let photo = try #require(visible.first { $0.id == "first" })
    let boundary = try #require(visible.first { $0.id == "literal" })
    #expect(WhatsAppInbox.chatItems([album, photo, boundary, photo], names: .init()).map(\.id) == ["album", "literal", "first"])
    #expect(WhatsAppInbox.chatItems([album, photo, photo, photo], names: .init()).count == 2)
}

@Test func consecutivePhotosGroupIntoAGalleryEvenWithoutAnAlbumWrapperOrWithReactions() throws {
    let base = Date(timeIntervalSince1970: 1_767_282_060)
    let iso = ISO8601DateFormatter()
    func photoRow(_ id: String, offset: TimeInterval, sender: String = "2@lid", caption: String = "", quote: String = "", kind: String = "") -> [String: Any] {
        var row: [String: Any] = [
            "ChatJID": "1@g.us", "MsgID": id, "SenderJID": sender, "SenderName": "Noor",
            "Timestamp": iso.string(from: base.addingTimeInterval(offset)),
            "FromMe": false, "Text": "", "DisplayText": "Sent image", "MediaType": "image",
            "MediaCaption": caption, "Revoked": false, "DeletedForMe": false,
        ]
        if !quote.isEmpty { row["quoted_msg_id"] = quote }
        if !kind.isEmpty { row["PayloadKind"] = kind }
        return row
    }
    let reaction: [String: Any] = [
        "ChatJID": "1@g.us", "MsgID": "r1", "SenderJID": "3@lid", "SenderName": "Sam",
        "Timestamp": iso.string(from: base.addingTimeInterval(5)),
        "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "",
        "ReactionToID": "p1", "ReactionEmoji": "🙏", "Revoked": false, "DeletedForMe": false,
    ]
    let rows: [[String: Any]] = [
        photoRow("p4", offset: 3),
        photoRow("p3", offset: 2),
        photoRow("p2-hd", offset: 1, kind: "dualUpload:p2"),
        photoRow("p2", offset: 1),
        reaction,
        photoRow("p1", offset: 0),
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let page = try WhatsAppInbox.timeline(data, in: "1@g.us", names: .init())
    #expect(page.reactions["p1"]?["3@lid"] == "🙏")
    let items = WhatsAppInbox.chatItems(page.messages, names: .init())
    #expect(items.count == 1)
    #expect(items[0].id == "p1")
    #expect(items[0].photos.map(\.id) == ["p1", "p2", "p3", "p4"])
    #expect(items[0].allMessages.map(\.id) == ["p1", "p2", "p3", "p4"])
    #expect(items[0].contains(messageID: "p3"))

    let chat = WhatsAppChat(jid: "1@g.us", name: "Group", kind: "group", last_message_ts: base.addingTimeInterval(10), archived: false, unread: true, unread_count: 4)
    var divider = try #require(WhatsAppInbox.UnreadDivider(chat: chat, shownRead: nil))
    #expect(divider.place(in: items, hasEarlier: false, canGrow: false) == .done)
    #expect(divider.band?.count == 4)
    #expect(divider.band?.item == "p1")

    let separatedRows: [[String: Any]] = [
        photoRow("late", offset: 120),
        photoRow("other", offset: 2, sender: "9@lid"),
        photoRow("quoted", offset: 1, quote: "orig"),
        photoRow("solo", offset: 0),
    ]
    let separatedData = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": separatedRows]])
    let separatedItems = WhatsAppInbox.chatItems(try WhatsAppInbox.timeline(separatedData, in: "1@g.us", names: .init()).messages, names: .init())
    #expect(separatedItems.map(\.id) == ["solo", "quoted", "other", "late"])
    #expect(separatedItems.allSatisfy { $0.photos.isEmpty })
}

@Test func explicitGroupParticipantOverridesAContradictoryDirection() throws {
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"123@s.whatsapp.net"}}"#.utf8))
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"123@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    let chat = "1@g.us"
    #expect(names.isOutgoing(chat: chat, sender: "456@lid", reported: false))
    #expect(names.isOutgoing(chat: chat, sender: "456:4@lid", reported: false))
    #expect(names.isOutgoing(chat: chat, sender: chat, reported: true))
    #expect(names.isOutgoing(chat: "789@s.whatsapp.net", sender: "789@s.whatsapp.net", reported: true))
    let row: [String: Any] = ["ChatJID": chat, "MsgID": "foreign", "SenderJID": "789@s.whatsapp.net", "SenderName": "Noor",
                              "FromMe": true, "Text": "Hello", "DisplayText": "Hello", "MediaType": "", "Revoked": false, "DeletedForMe": false]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row]]])
    #expect(try WhatsAppInbox.timeline(data, in: chat, names: names).messages.first?.FromMe == false)
    #expect(try WhatsAppInbox.previews(data, names: names)[chat]?.text == "Noor: Hello")
}

@Test func mentionsResolveFromTheLinkedDirectoryAcrossConversationSurfaces() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"345@lid","jid":"123@s.whatsapp.net","lid":"345@lid","name":"Noor Haddad","resolved":true}]}"#.utf8))
    let source = "(@345), @123! @789 a@345.example https://example.org/@345 `@345`"
    let expected = "(@Noor Haddad), @Noor Haddad! @789 a@345.example https://example.org/@345 `@345`"
    let row: [String: Any] = ["ChatJID": "1@g.us", "MsgID": "one", "SenderJID": "2@lid", "SenderName": "Sender", "FromMe": false,
                              "Text": source, "DisplayText": source, "MediaType": "", "Revoked": false, "DeletedForMe": false]
    let reply = row.merging(["MsgID": "two", "Text": "Reply", "DisplayText": "> @345\nReply", "quoted_msg_id": "one"]) { _, new in new }
    let photo = row.merging(["MsgID": "three", "MediaType": "image", "MediaCaption": "@345"]) { _, new in new }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row, reply, photo]]])
    let ids = WhatsAppInbox.identities(try WhatsAppInbox.records(data))
    #expect(ids.contains("345@lid") && ids.contains("345@s.whatsapp.net"))
    let page = try WhatsAppInbox.timeline(data, in: "1@g.us", names: names)
    #expect(page.messages.last?.body == expected)
    #expect(page.messages.last?.mentions?.map { (expected as NSString).substring(with: $0.range) } == ["@Noor Haddad", "@Noor Haddad"])
    #expect(page.quotes["two"]?.mentions.map(\.range) == [NSRange(location: 0, length: 12)])
    #expect(page.quotes["two"]?.excerpt == "@Noor Haddad")
    #expect(page.quotes["two"]?.mentions.first?.jid == "123@s.whatsapp.net")
    #expect(page.messages.first?.mentions?.first?.phone == "+123")
    #expect(WhatsAppMention(range: NSRange(location: 0,length: 2), jid: "345@lid", name: "Noor").phone == nil)
    #expect(page.messages.first?.MediaCaption == "@Noor Haddad")
    #expect(try WhatsAppInbox.previews(data, names: names)["1@g.us"]?.text == "Sender: " + expected)
}

@Test func transcriptContinuityUsesVerifiedAuthorTimeAndUniqueMessageIDsAcrossPages() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"123@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    func row(_ id: String, _ sender: String, _ time: String, kind: String = "") throws -> WhatsAppText {
        let fields: [String: Any] = ["MsgID":id,"ChatJID":"1@g.us","SenderJID":sender,"SenderName":"",
            "Text":kind.isEmpty ? id : "","DisplayText":"","MediaType":"","PayloadKind":kind,"FromMe":false,
            "Timestamp":"2026-01-01T" + time + "Z","Revoked":false,"DeletedForMe":false]
        let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":[fields]]])
        return try #require(WhatsAppInbox.records(data).first)
    }
    let first = try row("a","456@lid","12:00:00")
    let same = try row("b","123@s.whatsapp.net","12:00:30")
    let later = try row("c","456@lid","12:06:00")
    let group = try row("d","456@lid","12:06:01",kind:"stub:GROUP_CREATE")
    let again = try row("e","456@lid","12:06:02")
    let other = try row("f","789@lid","12:06:03")
    let newest = [other,again,group]
    let older = [group,later,same,first]
    let history = WhatsAppInbox.timeline(records:newest + older,cursor:"older",in:"1@g.us",names:names)
    let items = WhatsAppInbox.chatItems(history.messages,names:names)
    #expect(items.map(\.id) == ["a","b","c","d","e","f"])
    #expect(items.map(\.endsSenderRun) == [false,true,true,true,true,true])
    #expect(items.map(\.startsDay) == [true,false,false,false,false,false])
    #expect(items.map(\.startsSenderRun) == [true,false,true,true,true,true])
    #expect(history.cursor == "older")
}

@Test func sendReceiptMatchesCanonicalAliasAndSurfacesErrorMessage() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"14155550199@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))

    let directData = Data(#"{"success":true,"data":{"sent":true,"to":"14155550199@s.whatsapp.net","id":"msg-1"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(directData, in: "14155550199@s.whatsapp.net", names: names) == "14155550199@s.whatsapp.net")

    let aliasData = Data(#"{"success":true,"data":{"sent":true,"to":"456@lid","id":"msg-2"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(aliasData, in: "14155550199@s.whatsapp.net", names: names) == "14155550199@s.whatsapp.net")

    let unmappedData = Data(#"{"success":true,"data":{"sent":true,"to":"789@lid","id":"msg-4"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(unmappedData, in: "789@lid", names: names) == "789@lid")

    let deviceData = Data(#"{"success":true,"data":{"sent":true,"to":"14155550199:0@s.whatsapp.net","id":"msg-5"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(deviceData, in: "14155550199@s.whatsapp.net", names: names) == "14155550199@s.whatsapp.net")

    let otherData = Data(#"{"success":true,"data":{"sent":true,"to":"999@s.whatsapp.net","id":"msg-3"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(otherData, in: "14155550199@s.whatsapp.net", names: names) == nil)

    let missingIDData = Data(#"{"success":true,"data":{"sent":true,"to":"14155550199@s.whatsapp.net","id":""}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedChat(missingIDData, in: "14155550199@s.whatsapp.net", names: names) == nil)

    #expect(WhatsAppInbox.errorMessage(from: Data(#"{"success":false,"error":"Not registered on WhatsApp"}"#.utf8)) == "Not registered on WhatsApp")
    #expect(WhatsAppInbox.errorMessage(from: Data(#"{"success":true,"data":{}}"#.utf8)) == nil)
    #expect(WhatsAppInbox.errorMessage(from: Data(#"{"success":false,"error":"   "}"#.utf8)) == nil)
}

@Test func sendAndReactionReceiptsMatchCanonicalAliases() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"14155550199@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))

    let lidReceipt = Data(#"{"success":true,"data":{"sent":true,"to":"456@lid","id":"msg-1"}}"#.utf8)
    #expect(try WhatsAppInbox.accepted(lidReceipt, in: "14155550199@s.whatsapp.net", names: names))
    #expect(try !WhatsAppInbox.accepted(lidReceipt, in: "14155550100@s.whatsapp.net", names: names))

    let phoneReceipt = Data(#"{"success":true,"data":{"sent":true,"to":"14155550199@s.whatsapp.net","id":"msg-2"}}"#.utf8)
    #expect(try WhatsAppInbox.accepted(phoneReceipt, in: "456@lid", names: names))

    let deviceReceipt = Data(#"{"success":true,"data":{"sent":true,"to":"14155550199:2@s.whatsapp.net","id":"msg-3"}}"#.utf8)
    #expect(try WhatsAppInbox.accepted(deviceReceipt, in: "14155550199@s.whatsapp.net", names: names))

    let unrelatedLid = Data(#"{"success":true,"data":{"sent":true,"to":"789@lid","id":"msg-4"}}"#.utf8)
    #expect(try !WhatsAppInbox.accepted(unrelatedLid, in: "14155550199@s.whatsapp.net", names: names))

    let reactionLidReceipt = Data(#"{"success":true,"data":{"sent":true,"to":"456@lid","id":"react-1","target":"orig-1","reaction":"👍"}}"#.utf8)
    #expect(try WhatsAppInbox.acceptedReaction(reactionLidReceipt, in: "14155550199@s.whatsapp.net", target: "orig-1", emoji: "👍", names: names))
    #expect(try !WhatsAppInbox.acceptedReaction(reactionLidReceipt, in: "999@s.whatsapp.net", target: "orig-1", emoji: "👍", names: names))
    #expect(try !WhatsAppInbox.acceptedReaction(reactionLidReceipt, in: "14155550199@s.whatsapp.net", target: "other", emoji: "👍", names: names))
    #expect(try !WhatsAppInbox.acceptedReaction(reactionLidReceipt, in: "14155550199@s.whatsapp.net", target: "orig-1", emoji: "❤️", names: names))

    #expect(WhatsAppInbox.receiptDestination(lidReceipt) == "456@lid")
    #expect(WhatsAppInbox.receiptDestination(Data(#"{"success":true,"data":{"ok":true,"chat":"14155550199@s.whatsapp.net"}}"#.utf8)) == "14155550199@s.whatsapp.net")
    #expect(WhatsAppInbox.receiptDestination(Data(#"{"success":false,"data":{"to":"456@lid"}}"#.utf8)) == nil)
    #expect(WhatsAppInbox.receiptDestination(Data(#"{"success":true,"data":{"to":""}}"#.utf8)) == nil)

    let historyData = Data(#"{"success":true,"data":{"messages":[{"ChatJID":"456@lid","MsgID":"m-alias","SenderName":"Noor","SenderJID":"456@lid","FromMe":false,"Text":"Hello","DisplayText":"Hello","MediaType":"","DeletedForMe":false,"Revoked":false}]}}"#.utf8)
    #expect(try WhatsAppInbox.messages(historyData, in: "14155550199@s.whatsapp.net", names: names).map(\.id) == ["m-alias"])
}

@Test func whatsAppOutboxTracksOptimisticLifecyclePersistenceFailureRetryAndReconciliation() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"15550001111@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    let now = Date(timeIntervalSince1970: 1_765_000_000)

    let mention = WhatsAppMention(range: NSRange(location: 3, length: 12), jid: "15550002222@s.whatsapp.net", name: "Noor Haddad")
    let quoted = WhatsAppPendingMessage(
        id: "p-1",
        account: "acct-1",
        chatJID: "15550001111@s.whatsapp.net",
        text: "Hi @Noor Haddad",
        wireText: "Hi @15550002222",
        createdAt: now,
        quoteID: "orig-1",
        quoteSender: "456@lid",
        quoteAuthor: "Noor Haddad",
        quoteExcerpt: "Earlier line",
        mentionJIDs: ["15550002222@s.whatsapp.net"],
        mentions: [mention]
    )
    #expect(quoted.isProcessing)
    #expect(!quoted.canRetry)
    #expect(quoted.previewText == "Hi @Noor Haddad")
    #expect(quoted.quote?.author == "Noor Haddad")
    let projected = quoted.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net")
    #expect(projected.FromMe)
    #expect(projected.quoted_msg_id == "orig-1")
    #expect(projected.mentions == [mention])

    let attachment = WhatsAppPendingMessage(
        id: "p-file",
        account: "acct-1",
        chatJID: "15550001111@s.whatsapp.net",
        text: "",
        createdAt: now.addingTimeInterval(5),
        attachmentPath: "/tmp/Agenda.pdf",
        attachmentName: "Agenda.pdf"
    )
    #expect(attachment.previewText == "Agenda.pdf")
    let projectedFile = attachment.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net")
    #expect(projectedFile.MediaType == "document")
    #expect(projectedFile.Filename == "Agenda.pdf")
    #expect(projectedFile.BananaMediaFile == "/tmp/Agenda.pdf")

    var outbox = WhatsAppOutbox()
    outbox.enqueue(quoted)
    let data = try JSONEncoder().encode(outbox)
    var restored = try JSONDecoder().decode(WhatsAppOutbox.self, from: data)
    restored.markInterruptedAsUnconfirmed()
    #expect(restored.items.first?.status == .unconfirmed)
    #expect(restored.items.first?.canRetry == false)

    restored.markFailed(id: "p-1", message: "Offline")
    #expect(restored.items.first?.status == .failed)
    #expect(restored.items.first?.canRetry == true)
    #expect(restored.items.first?.errorMessage == "Offline")
    restored.markSending(id: "p-1")
    #expect(restored.items.first?.status == .sending)
    #expect(restored.items.first?.errorMessage == nil)

    let lidSendReceipt = Data(#"{"success":true,"data":{"sent":true,"to":"456@lid","id":"srv-1"}}"#.utf8)
    let ackID = try WhatsAppInbox.acceptedMessageID(lidSendReceipt, in: "15550001111@s.whatsapp.net", names: names)
    #expect(ackID == "srv-1")
    #expect(WhatsAppAction.send("15550001111@s.whatsapp.net", "Hi").acknowledgedID(lidSendReceipt, in: "15550001111@s.whatsapp.net", names: names) == "srv-1")

    restored.markSent(id: "p-1", serverID: ackID)
    let dupA = WhatsAppPendingMessage(id: "p-dup-a", account: "acct-1", chatJID: "456@lid", text: "Ok", createdAt: now.addingTimeInterval(10), status: .sent)
    let dupB = WhatsAppPendingMessage(id: "p-dup-b", account: "acct-1", chatJID: "456@lid", text: "Ok", createdAt: now.addingTimeInterval(12), status: .unconfirmed)
    let failedItem = WhatsAppPendingMessage(id: "p-fail", account: "acct-1", chatJID: "456@lid", text: "Ok", createdAt: now.addingTimeInterval(14), status: .failed, errorMessage: "Rejected")
    let otherAccount = WhatsAppPendingMessage(id: "p-other", account: "acct-2", chatJID: "15550001111@s.whatsapp.net", text: "Ok", createdAt: now.addingTimeInterval(10), status: .sent, serverID: "srv-1")
    restored.enqueue(dupA)
    restored.enqueue(dupB)
    restored.enqueue(failedItem)
    restored.enqueue(otherAccount)

    let serverAck = quoted.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net")
    let serverExact = WhatsAppText(
        ChatJID: "456@lid", MsgID: "srv-1", SenderName: "You", SenderJID: "15550009999@s.whatsapp.net",
        Timestamp: now.addingTimeInterval(1), ChatName: nil, quoted_msg_id: nil, quoted_sender_jid: nil,
        MediaCaption: nil, Filename: nil, ReactionToID: nil, ReactionEmoji: nil, FromMe: true,
        DisplayText: serverAck.DisplayText, Text: serverAck.Text, MediaType: "", Revoked: false, DeletedForMe: false,
        BananaLocation: nil, BananaPollTarget: nil, BananaPoll: nil, BananaArchiveNotice: nil, PayloadKind: nil,
        BananaMediaFile: nil, Buttons: nil, ReadBy: nil, DeliveredTo: nil, Edited: nil, IsForwarded: nil, mentions: nil
    )
    let serverOk = WhatsAppText(
        ChatJID: "15550001111@s.whatsapp.net", MsgID: "srv-ok", SenderName: "You", SenderJID: "15550009999@s.whatsapp.net",
        Timestamp: now.addingTimeInterval(15), ChatName: nil, quoted_msg_id: nil, quoted_sender_jid: nil,
        MediaCaption: nil, Filename: nil, ReactionToID: nil, ReactionEmoji: nil, FromMe: true,
        DisplayText: "Ok", Text: "Ok", MediaType: "", Revoked: false, DeletedForMe: false,
        BananaLocation: nil, BananaPollTarget: nil, BananaPoll: nil, BananaArchiveNotice: nil, PayloadKind: nil,
        BananaMediaFile: nil, Buttons: nil, ReadBy: nil, DeliveredTo: nil, Edited: nil, IsForwarded: nil, mentions: nil
    )

    let changed = restored.reconcile(with: [serverExact, serverOk], in: "15550001111@s.whatsapp.net", account: "acct-1", names: names)
    #expect(changed)
    #expect(restored.items.map(\.id) == ["p-dup-b", "p-fail", "p-other"])

    var repeated = WhatsAppOutbox(items: [dupA, dupB])
    repeated.markSent(id: dupA.id, serverID: "srv-ok")
    repeated.markSent(id: dupB.id, serverID: "srv-next", localCopySaved: false)
    let firstPass = repeated.reconcile(with: [serverOk], in: serverOk.ChatJID, account: "acct-1", names: names)
    let secondPass = repeated.reconcile(with: [serverOk], in: serverOk.ChatJID, account: "acct-1", names: names)
    #expect(firstPass)
    #expect(!secondPass)
    #expect(repeated.items.map(\.serverID) == ["srv-next"])
    #expect(repeated.items.first?.canRetry == false)
    #expect(repeated.items.first?.errorMessage != nil)
}

private func archiveRow(_ id: String, at second: TimeInterval, text: String = "Example") -> WhatsAppText {
    WhatsAppText(ChatJID: "1@g.us", MsgID: id, SenderName: "Noor Haddad", SenderJID: "15550001111@s.whatsapp.net",
                 Timestamp: Date(timeIntervalSince1970: second), ChatName: nil, quoted_msg_id: nil, quoted_sender_jid: nil,
                 MediaCaption: nil, Filename: nil, ReactionToID: nil, ReactionEmoji: nil, FromMe: false, DisplayText: text,
                 Text: text, MediaType: "", Revoked: false, DeletedForMe: false, BananaLocation: nil, BananaPollTarget: nil,
                 BananaPoll: nil, BananaArchiveNotice: nil, PayloadKind: nil, BananaMediaFile: nil, Buttons: nil, ReadBy: nil,
                 DeliveredTo: nil, Edited: nil, IsForwarded: nil, mentions: nil)
}

@Test func archivedHistoryTakesFresherCopiesAndNewMessagesFromTheMac() {
    let archive = WhatsAppInbox.Timeline(quotes: ["2": .init(author: "You", excerpt: "Old")],
                                         messages: [archiveRow("1", at: 10), archiveRow("2", at: 20), archiveRow("3", at: 30)],
                                         reactions: ["1": ["me": "👍"], "2": ["me": "👍"]], cursor: "older")
    let live = WhatsAppInbox.Timeline(quotes: ["2": .init(author: "You", excerpt: "New")],
                                      messages: [archiveRow("4", at: 40), archiveRow("3", at: 30, text: "Edited")],
                                      reactions: ["2": ["me": ""]], cursor: "mac-earlier")
    let merged = WhatsAppInbox.merged(archive: archive, live: live, complete: false)
    #expect(merged.messages.map(\.id) == ["1", "2", "3", "4"])
    #expect(merged.messages[2].Text == "Edited")
    #expect(merged.quotes["2"]?.excerpt == "New")
    #expect(merged.reactions == ["1": ["me": "👍"], "2": ["me": ""]])
    #expect(merged.cursor == "older")
    let again = WhatsAppInbox.merged(archive: merged, live: live, complete: false)
    #expect(again.messages.map(\.id) == merged.messages.map(\.id))
}

@Test func archivedHistoryIsServedAloneWhenNoMacAnswers() {
    let archive = WhatsAppInbox.Timeline(messages: [archiveRow("1", at: 10), archiveRow("2", at: 20)], cursor: nil)
    #expect(WhatsAppInbox.merged(archive: archive, live: nil, complete: true).messages.map(\.id) == ["1", "2"])
    #expect(WhatsAppInbox.merged(archive: archive, live: WhatsAppInbox.Timeline(), complete: true).cursor == nil)
}

@Test func macHistoryIsChronologicalWhenThePhoneHasNoArchive() {
    let live = WhatsAppInbox.Timeline(messages: [archiveRow("3", at: 30), archiveRow("1", at: 10), archiveRow("2", at: 20)], cursor: "mac-earlier")
    for archive in [nil, WhatsAppInbox.Timeline()] {
        let merged = WhatsAppInbox.merged(archive: archive, live: live, complete: false)
        #expect(merged.messages.map(\.id) == ["1", "2", "3"])
        #expect(merged.cursor == "mac-earlier")
    }
    #expect(WhatsAppInbox.merged(archive: nil, live: nil, complete: false).messages.isEmpty)
}

@Test func aGapBetweenTheArchiveAndTheMacShowsOnlyTheMacPage() {
    let archive = WhatsAppInbox.Timeline(messages: [archiveRow("1", at: 10), archiveRow("2", at: 20)], cursor: "older")
    let live = WhatsAppInbox.Timeline(messages: [archiveRow("8", at: 80), archiveRow("9", at: 90)], cursor: "mac-earlier")
    let gapped = WhatsAppInbox.merged(archive: archive, live: live, complete: false)
    #expect(gapped.messages.map(\.id) == ["8", "9"])
    #expect(gapped.cursor == "mac-earlier")
    var whole = live
    whole.cursor = nil
    #expect(WhatsAppInbox.merged(archive: archive, live: whole, complete: false).messages.map(\.id) == ["1", "2", "8", "9"])
}

@Test func earlierMessagesComeFromTheMacOnlyWhileTheArchiveIsIncomplete() {
    let archive = WhatsAppInbox.Timeline(messages: [archiveRow("2", at: 20), archiveRow("3", at: 30)], cursor: nil)
    let live = WhatsAppInbox.Timeline(messages: [archiveRow("3", at: 30), archiveRow("4", at: 40)], cursor: "mac-earlier")
    #expect(WhatsAppInbox.merged(archive: archive, live: live, complete: false).cursor == "mac-earlier")
    #expect(WhatsAppInbox.merged(archive: archive, live: live, complete: true).cursor == nil)
}

@Test func aRecordWithNoContentAndNoClassificationIsNotAMessageFromAnyone() throws {
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"123@s.whatsapp.net"}}"#.utf8))
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"123@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    let chat = "1@g.us"
    func row(_ id: String, sender: String = "456@lid", text: String = "", fields: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["ChatJID": chat, "MsgID": id, "SenderName": sender == "456@lid" ? "" : "Noor Haddad",
                                   "SenderJID": sender, "FromMe": false, "Text": text,
                                   "DisplayText": text.isEmpty ? "(message)" : text, "MediaType": "",
                                   "DeletedForMe": false, "Revoked": false]
        return base.merging(fields) { _, override in override }
    }
    let blanks = [row("stored"), row("unnamed", fields: ["PayloadKind": ""]), row("empty", fields: ["PayloadKind": "empty"]),
                  row("context", fields: ["PayloadKind": "messageContextInfo"]), row("participant", sender: "789@lid")]
    let rows = blanks + [row("answer", sender: "789@lid", text: "Sure", fields: ["quoted_msg_id": "stored", "quoted_sender_jid": "456@lid"]),
                         row("joined", fields: ["PayloadKind": "stub:GROUP_PARTICIPANT_ADD"]),
                         row("mine", text: "On my way"), row("theirs", sender: "789@lid", text: "Hello")]
    let records = try rows.map { try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: $0)) }
    for blank in records.prefix(blanks.count) {
        #expect(blank.isUnclassifiedBlank)
        #expect(blank.isProtocolOnly)
        #expect(blank.BananaNotice == nil)
        #expect(!blank.isInboundReadBoundary)
        #expect(!names.isOutgoing(blank))
    }
    for cursor in [nil, "older"] {
        let page: [String: Any] = cursor.map { ["messages": rows, "page": ["next_cursor": $0]] } ?? ["messages": rows]
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": page])
        let timeline = try WhatsAppInbox.timeline(data, in: chat, names: names)
        #expect(timeline.messages.map(\.id) == ["theirs", "mine", "joined", "answer"])
        #expect(timeline.messages.map(\.FromMe) == [false, true, false, false])
        #expect(timeline.messages.map(\.body) == ["Hello", "On my way", "Group member added", "Sure"])
        #expect(timeline.quotes["answer"]?.excerpt == "Original message unavailable")
        #expect(timeline.cursor == cursor)
        #expect(WhatsAppInbox.chatItems(timeline.messages, names: names).map(\.id) == ["theirs", "mine", "joined", "answer"])
        #expect(try WhatsAppInbox.messages(data, in: chat, names: names).map(\.id) == ["theirs", "mine", "joined", "answer"])
        #expect(try WhatsAppInbox.previews(data, names: names).mapValues(\.text) == [chat: "Noor Haddad: Sure"])
    }
    #expect(WhatsAppInbox.previews(Array(records.prefix(blanks.count)), names: names).isEmpty)
    #expect(WhatsAppInbox.timeline(records: Array(records.prefix(blanks.count)), cursor: nil, in: chat, names: names).messages.isEmpty)
    let reported = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject:
        row("left", sender: "789@lid", fields: ["PayloadKind": "stub:GROUP_PARTICIPANT_LEAVE", "FromMe": true])))
    #expect(names.isOutgoing(reported))
    #expect(!names.isOutgoing(chat: chat, sender: reported.SenderJID, reported: reported.FromMe))
}

private func reactionRow(_ id: String, to target: String, emoji: String, fromMe: Bool, at second: TimeInterval) throws -> WhatsAppText {
    let fields: [String: Any] = ["ChatJID": "15550001111@s.whatsapp.net", "MsgID": id, "SenderName": fromMe ? "" : "Noor Haddad",
                                 "SenderJID": fromMe ? "15550009999@s.whatsapp.net" : "15550001111@s.whatsapp.net",
                                 "Timestamp": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: second)),
                                 "FromMe": fromMe, "Text": "", "DisplayText": "", "MediaType": "",
                                 "ReactionToID": target, "ReactionEmoji": emoji, "DeletedForMe": false, "Revoked": false]
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: fields))
}

@Test func aReactionShowsAtOnceAndALaterChoiceReplacesItInTheSameQueue() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"15550001111@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let confirmed = ["m1": ["15550001111@s.whatsapp.net": "😂"]]
    var outbox = WhatsAppOutbox()
    let first = outbox.react("👍", to: "m1", sender: "15550001111@s.whatsapp.net", in: "15550001111@s.whatsapp.net",
                             account: "acct-1", names: names, at: now)
    #expect(first.status == .sending)
    #expect(outbox.showing(confirmed, in: "456@lid", account: "acct-1", names: names, at: now)["m1"] == [
        "15550001111@s.whatsapp.net": "😂", "me": "👍"])
    let second = outbox.react("❤️", to: "m1", sender: "15550001111@s.whatsapp.net", in: "456@lid",
                              account: "acct-1", names: names, at: now.addingTimeInterval(1))
    #expect(outbox.reactions.map(\.id) == [second.id])
    #expect(outbox.reaction(to: "m1", in: "15550001111@s.whatsapp.net", account: "acct-1", names: names, at: now)?.emoji == "❤️")
    outbox.markReactionSent(id: first.id, at: now)
    #expect(outbox.reactions.first?.status == .sending)
    #expect(outbox.showing(confirmed, in: "15550001111@s.whatsapp.net", account: "acct-2", names: names, at: now) == confirmed)
    #expect(outbox.reaction(to: "m1", in: "15550001111@s.whatsapp.net", account: "acct-2", names: names, at: now) == nil)
}

@Test func pendingReactionsOutliveARelaunchAndResumeBecauseRepeatingOneIsHarmless() throws {
    let names = WhatsAppNames()
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    var outbox = WhatsAppOutbox(items: [WhatsAppPendingMessage(id: "p-1", account: "acct-1", chatJID: "1@g.us", text: "Hi", createdAt: now)])
    let sending = outbox.react("👍", to: "m1", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    let failed = outbox.react("", to: "m2", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    outbox.markReactionFailed(id: failed.id, message: "WhatsApp is offline")
    var restored = try JSONDecoder().decode(WhatsAppOutbox.self, from: JSONEncoder().encode(outbox))
    restored.markInterruptedAsUnconfirmed()
    #expect(restored.items.first?.status == .unconfirmed)
    #expect(restored.resumableReactions.map(\.id) == [sending.id])
    #expect(restored.reactions.last?.canRetry == true)
    #expect(restored.reactions.last?.errorMessage == "WhatsApp is offline")

    let earlierBuild = Data(#"{"items":[]}"#.utf8)
    #expect(try JSONDecoder().decode(WhatsAppOutbox.self, from: earlierBuild) == WhatsAppOutbox())

    restored.markReactionSending(id: failed.id)
    #expect(restored.reactions.last?.status == .sending)
    #expect(restored.reactions.last?.errorMessage == nil)
    restored.removeReaction(id: failed.id)
    #expect(restored.showing([:], in: "1@g.us", account: "acct-1", names: names, at: now) == ["m1": ["me": "👍"]])

    var reactionOnly = WhatsAppOutbox()
    #expect(reactionOnly.isEmpty)
    let only = reactionOnly.react("👍", to: "m1", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    #expect(!reactionOnly.isEmpty)
    reactionOnly.removeReaction(id: only.id)
    #expect(reactionOnly.isEmpty)
}

@Test func theRealReactionReplacesThePendingOneWithoutAFlicker() throws {
    let names = WhatsAppNames()
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let chat = "15550001111@s.whatsapp.net"
    var outbox = WhatsAppOutbox()
    let changed = outbox.react("❤️", to: "m1", sender: chat, in: chat, account: "acct-1", names: names, at: now)
    let removed = outbox.react("", to: "m2", sender: chat, in: chat, account: "acct-1", names: names, at: now)
    let stale = try WhatsAppInbox.timeline(records: [reactionRow("r1", to: "m1", emoji: "👍", fromMe: true, at: 10),
                                                     reactionRow("r2", to: "m2", emoji: "😮", fromMe: true, at: 11)],
                                           cursor: nil, in: chat, names: names).reactions
    #expect(stale == ["m1": ["me": "👍"], "m2": ["me": "😮"]])

    let reconciled1 = outbox.reconcileReactions(with: ["m1": ["me": "❤️"]], in: chat, account: "acct-1", names: names, at: now)
    #expect(!reconciled1)
    outbox.markReactionSent(id: changed.id, at: now)
    outbox.markReactionSent(id: removed.id, at: now)
    let before = outbox.showing(stale, in: chat, account: "acct-1", names: names, at: now)
    #expect(before == ["m1": ["me": "❤️"], "m2": ["me": ""]])
    let reconciled2 = outbox.reconcileReactions(with: stale, in: chat, account: "acct-1", names: names, at: now)
    #expect(!reconciled2)
    #expect(outbox.reactions.count == 2)

    let fresh = try WhatsAppInbox.timeline(records: [reactionRow("r4", to: "m2", emoji: "", fromMe: true, at: 13),
                                                     reactionRow("r3", to: "m1", emoji: "❤️", fromMe: true, at: 12),
                                                     reactionRow("r1", to: "m1", emoji: "👍", fromMe: true, at: 10),
                                                     reactionRow("r2", to: "m2", emoji: "😮", fromMe: true, at: 11),
                                                     reactionRow("r5", to: "m1", emoji: "😂", fromMe: false, at: 14)],
                                           cursor: nil, in: chat, names: names).reactions
    let reconciled3 = outbox.reconcileReactions(with: fresh, in: chat, account: "acct-1", names: names, at: now)
    #expect(reconciled3)
    #expect(outbox.reactions.isEmpty)
    #expect(outbox.showing(fresh, in: chat, account: "acct-1", names: names, at: now)["m1"]?["me"] == before["m1"]?["me"])
    #expect(WhatsAppReactionSummary(fresh["m2"] ?? [:]).isEmpty)
    let reconciled4 = outbox.reconcileReactions(with: fresh, in: chat, account: "acct-1", names: names, at: now)
    #expect(!reconciled4)
}

@Test func aSentReactionThatNeverComesBackStopsMaskingTheConversationAfterTheWindow() {
    let names = WhatsAppNames()
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    var outbox = WhatsAppOutbox()
    let sent = outbox.react("🙏", to: "m1", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    let failed = outbox.react("👍", to: "m2", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    outbox.markReactionSent(id: sent.id, at: now)
    outbox.markReactionFailed(id: failed.id, message: nil)
    let queued = outbox.react("😮", to: "m3", sender: "2@lid", in: "1@g.us", account: "acct-1", names: names, at: now)
    outbox.markReactionQueued(id: queued.id, relayActionID: "action-1")
    #expect(outbox.reactions.last?.isQueued == true)
    #expect(outbox.resumableReactions.isEmpty)
    let later = now.addingTimeInterval(WhatsAppPendingReaction.confirmationWindow)
    #expect(outbox.reaction(to: "m3", in: "1@g.us", account: "acct-1", names: names, at: later.addingTimeInterval(3600))?.isQueued == true)
    outbox.markReactionSent(id: queued.id, at: later)
    outbox.removeReaction(id: queued.id)
    #expect(outbox.showing([:], in: "1@g.us", account: "acct-1", names: names, at: later) == ["m2": ["me": "👍"]])
    #expect(outbox.reaction(to: "m1", in: "1@g.us", account: "acct-1", names: names, at: later) == nil)
    let reconciled5 = outbox.reconcileReactions(with: [:], in: "1@g.us", account: "acct-1", names: names, at: later)
    #expect(reconciled5)
    #expect(outbox.reactions.map(\.id) == [failed.id])
}

@Test func aReactionSummaryCountsEachEmojiAndPutsYoursFirst() {
    let summary = WhatsAppReactionSummary(["me": "👍", "2@lid": "👍", "3@lid": "😂", "4@lid": "", "5@lid": "❤️", "6@lid": "😮"])
    #expect(summary.groups.map(\.emoji) == ["👍", "❤️", "😂", "😮"])
    #expect(summary.groups.first == .init(emoji: "👍", count: 2, includesMine: true))
    #expect(summary.shown == ["👍", "❤️", "😂"])
    #expect(summary.total == 5)
    #expect(summary.mine == "👍")
    #expect(summary.reactors.first?.isMine == true)
    #expect(summary.reactors.map(\.actor) == ["me", "2@lid", "3@lid", "5@lid", "6@lid"])
    #expect(summary.spoken == "👍 2, ❤️ 1, 😂 1, 😮 1, yours 👍")
    #expect(WhatsAppReactionSummary(["me": ""]).isEmpty)
    #expect(WhatsAppReactionSummary.quick.allSatisfy(WhatsAppInbox.isReactionEmoji))
}

@Test func aReactionOfYourOwnJoinsTheChoicesWithinTheRoomThereIs() {
    let quick = WhatsAppReactionSummary.quick
    #expect(WhatsAppReactionSummary.choices(mine: nil) == quick)
    #expect(WhatsAppReactionSummary.choices(mine: "❤️", room: 6) == quick)
    #expect(WhatsAppReactionSummary.choices(mine: "🎉") == quick + ["🎉"])
    #expect(WhatsAppReactionSummary.choices(mine: "🎉", room: 6) == Array(quick.prefix(5)) + ["🎉"])
    #expect(WhatsAppReactionSummary.choices(mine: "", room: 6) == quick)
}

private let unreadChat = "1@g.us"
private let unreadStart = Date(timeIntervalSince1970: 1_797_400_000)

private func unreadRow(_ id: String, at second: Int, fromMe: Bool = false, text: String? = nil,
                       fields: [String: Any] = [:]) -> [String: Any] {
    let body = text ?? id
    let base: [String: Any] = ["ChatJID": unreadChat, "MsgID": id, "SenderName": fromMe ? "" : "Noor Haddad",
                               "SenderJID": fromMe ? "15550100999@s.whatsapp.net" : "15550100101@s.whatsapp.net",
                               "FromMe": fromMe, "Text": body, "DisplayText": body, "MediaType": "",
                               "Revoked": false, "DeletedForMe": false,
                               "Timestamp": ISO8601DateFormatter().string(from: unreadStart.addingTimeInterval(TimeInterval(second)))]
    return base.merging(fields) { _, override in override }
}

private func unreadItems(_ rows: [[String: Any]]) throws -> [WhatsAppInbox.ChatItem] {
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": Array(rows.reversed())]])
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"15550100999@s.whatsapp.net"}}"#.utf8))
    let timeline = WhatsAppInbox.timeline(records: try WhatsAppInbox.records(data), cursor: nil, in: unreadChat, names: names)
    #expect(timeline.messages.filter(\.FromMe).map(\.id) == rows.filter { $0["FromMe"] as? Bool == true }.map { $0["MsgID"] as! String })
    return WhatsAppInbox.chatItems(timeline.messages, names: names)
}

private func unreadState(unread: Bool, count: Int?, last second: Int) -> WhatsAppChat {
    WhatsAppChat(jid: unreadChat, name: "Study group", kind: "group",
                 last_message_ts: unreadStart.addingTimeInterval(TimeInterval(second)), archived: false, unread: unread, unread_count: count)
}

private func mixedUnreadRun() -> [[String: Any]] {
    [
        unreadRow("r00", at: 0), unreadRow("r01", at: 60, fromMe: true), unreadRow("r02", at: 120),
        unreadRow("u03", at: 180),
        unreadRow("u04", at: 240, text: "", fields: ["DisplayText": "(message)", "PayloadKind": "stub:GROUP_PARTICIPANT_ADD"]),
        unreadRow("u05", at: 300, text: "[Album: 2 images]"),
        unreadRow("u06", at: 301, text: "Sent image", fields: ["MediaType": "image"]),
        unreadRow("u07", at: 302, text: "Sent image", fields: ["MediaType": "image"]),
        unreadRow("u08", at: 360, fromMe: true),
        unreadRow("u09", at: 420, text: "", fields: ["DisplayText": "(message)", "PayloadKind": "protocolMessage:GROUP_MEMBER_LABEL_CHANGE"]),
        unreadRow("u10", at: 480, text: "", fields: ["ReactionToID": "u03", "ReactionEmoji": "👍"]),
        unreadRow("u11", at: 540),
    ]
}

@Test func theUnreadBandSitsAboveTheFirstUnreadMessageAndCountsOnlyWhatTheInboxCounts() throws {
    let items = try unreadItems(mixedUnreadRun())
    #expect(items.map(\.id) == ["r00", "r01", "r02", "u03", "u04", "u05", "u08", "u11"])
    #expect(items.first { $0.id == "u05" }?.photos.map(\.id) == ["u06", "u07"])
    var divider = try #require(WhatsAppInbox.UnreadDivider(chat: unreadState(unread: true, count: 5, last: 540), shownRead: nil))
    let opening = divider.place(in: items, hasEarlier: false, canGrow: true)
    #expect(opening == .done)
    #expect(divider.band == WhatsAppInbox.UnreadBand(item: "u03", count: 4))
    #expect(divider.band?.label == "4 unread messages")
}

@Test func theUnreadBandStaysPutWhileMessagesArriveAndAfterTheChatIsRead() throws {
    let snapshot = unreadState(unread: true, count: 5, last: 540)
    let arrivals = mixedUnreadRun() + [unreadRow("n12", at: 600), unreadRow("n13", at: 660, text: "[Album: 1 images]"),
                                     unreadRow("n14", at: 661, text: "Sent image", fields: ["MediaType": "image"])]
    var divider = try #require(WhatsAppInbox.UnreadDivider(chat: snapshot, shownRead: nil))
    let opening = divider.place(in: try unreadItems(mixedUnreadRun()), hasEarlier: false, canGrow: true)
    #expect(opening == .done)
    let placed = divider.band
    let afterArrivals = divider.place(in: try unreadItems(arrivals), hasEarlier: false, canGrow: true)
    #expect(afterArrivals == .done)
    #expect(divider.band == placed)

    var openedAfterArrivals = try #require(WhatsAppInbox.UnreadDivider(chat: snapshot, shownRead: nil))
    _ = openedAfterArrivals.place(in: try unreadItems(arrivals), hasEarlier: false, canGrow: true)
    #expect(openedAfterArrivals.band == WhatsAppInbox.UnreadBand(item: "u03", count: 6))

    var read = snapshot
    read.unread = false
    read.unread_count = 0
    #expect(WhatsAppInbox.UnreadDivider(chat: read, shownRead: nil) == nil)
    #expect(WhatsAppInbox.UnreadDivider(chat: snapshot, shownRead: true) == nil)
}

@Test func markUnreadShowsOneUnreadMessageAboveTheNewestIncomingMessage() throws {
    let items = try unreadItems(mixedUnreadRun() + [unreadRow("o12", at: 600, fromMe: true)])
    let marked = unreadState(unread: true, count: 0, last: 600)
    let pending = unreadState(unread: false, count: 0, last: 600)
    for (chat, shownRead) in [(marked, nil), (pending, false)] as [(WhatsAppChat, Bool?)] {
        var divider = try #require(WhatsAppInbox.UnreadDivider(chat: chat, shownRead: shownRead))
        #expect(divider.run == 1)
        _ = divider.place(in: items, hasEarlier: true, canGrow: true)
        #expect(divider.band == WhatsAppInbox.UnreadBand(item: "u11", count: 1))
        #expect(divider.band?.label == "1 unread message")
    }
}

@Test func anUnreadChatWithoutACountDrawsNoBand() {
    #expect(WhatsAppInbox.UnreadDivider(chat: unreadState(unread: true, count: nil, last: 540), shownRead: nil) == nil)
    #expect(WhatsAppInbox.UnreadDivider(chat: unreadState(unread: false, count: nil, last: 540), shownRead: nil) == nil)
    #expect(WhatsAppInbox.UnreadDivider(chat: unreadState(unread: false, count: nil, last: 540), shownRead: false)?.run == 1)
}

@Test func anUnreadRunLongerThanThePageReadsALongerPageUntilTheLongestOne() throws {
    let rows = (0..<6).map { unreadRow("m\($0)", at: $0 * 60, fromMe: $0 == 0) }
    let items = try unreadItems(rows)
    let chat = unreadState(unread: true, count: 9, last: 300)
    var growing = try #require(WhatsAppInbox.UnreadDivider(chat: chat, shownRead: nil))
    let firstPage = growing.place(in: items, hasEarlier: true, canGrow: true)
    #expect(firstPage == .earlier)
    #expect(growing.band == nil && !growing.settled)
    var capped = growing
    let longestPage = capped.place(in: items, hasEarlier: true, canGrow: false)
    #expect(longestPage == .done)
    #expect(capped.band == WhatsAppInbox.UnreadBand(item: "m1", count: 9))
    var whole = growing
    let wholeHistory = whole.place(in: items, hasEarlier: false, canGrow: true)
    #expect(wholeHistory == .done)
    #expect(whole.band == WhatsAppInbox.UnreadBand(item: "m1", count: 5))
    #expect([75, 150, 250].map(WhatsAppInbox.UnreadDivider.grown) == [150, 250, 250])
    #expect([50, 100, 200].map(WhatsAppInbox.UnreadDivider.grown) == [100, 200, 250])
}

@Test func aChatOpenedWithUnreadMessagesHoldsTheBandUntilThePersonScrolls() {
    let band = WhatsAppInbox.UnreadBand(item: "u03", count: 4)
    var hold = WhatsAppInbox.ReadingHold(anchor: nil)
    hold.showUnread(nil)
    #expect(hold.target == .latest)
    hold.showUnread(band)
    #expect(hold.target == .unread("u03"))
    hold.userStopped(atLatest: true)
    #expect(hold.target == .unread("u03"))
    hold.userMoved()
    #expect(hold.target == nil)
    hold.userStopped(atLatest: true)
    hold.showUnread(band)
    #expect(hold.target == .latest)

    var found = WhatsAppInbox.ReadingHold(anchor: "found")
    found.showUnread(band)
    #expect(found.target == .message("found"))
    found.show(anchor: nil)
    found.showUnread(band)
    #expect(found.target == .latest)

    var sending = WhatsAppInbox.ReadingHold(anchor: nil)
    sending.show(anchor: nil)
    sending.showUnread(band)
    #expect(sending.target == .latest)
}

@Test func theUnreadRunFitsWhenEverythingFromTheBandDownIsOnScreen() {
    #expect(WhatsAppInbox.UnreadBand.runFits(bandTop: 100, contentHeight: 700, visibleHeight: 600))
    #expect(!WhatsAppInbox.UnreadBand.runFits(bandTop: 50, contentHeight: 700, visibleHeight: 600))
    #expect(!WhatsAppInbox.UnreadBand.runFits(bandTop: 0, contentHeight: 0, visibleHeight: 0))
    #expect(WhatsAppInbox.UnreadBand(item: "a", count: 12).label == "12 unread messages")
}

@Test func chatListsCarryTheUnreadCountWhenTheStoreHasOne() throws {
    let rows: [[String: Any]] = [
        ["jid": "1@g.us", "name": "", "kind": "group", "archived": false, "last_message_ts": "2026-12-01T12:00:00Z",
         "unread": true, "unread_count": 3],
        ["jid": "2@g.us", "name": "", "kind": "group", "archived": false, "last_message_ts": "2026-12-01T12:00:00Z", "unread": true],
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": rows])
    #expect(try WhatsAppInbox.chats(data).map(\.unread_count) == [3, nil])
}

@Test func aPendingPhotoOrVideoShowsAsThatMediaWithItsCaption() {
    let photo = WhatsAppPendingMessage(account: "acct-1", chatJID: "1@g.us", text: "Trail map",
                                       attachmentPath: "/outbox/a/photo-1.jpg", attachmentName: "photo-1.jpg")
    let shownPhoto = photo.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net")
    #expect(shownPhoto.MediaType == "image")
    #expect(shownPhoto.MediaCaption == "Trail map")
    #expect(shownPhoto.BananaMediaFile == "/outbox/a/photo-1.jpg")
    #expect(!photo.isVideo)

    let video = WhatsAppPendingMessage(account: "acct-1", chatJID: "1@g.us", text: " ",
                                       attachmentPath: "/outbox/b/video-1.mp4", attachmentName: "video-1.mp4")
    let shownVideo = video.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net")
    #expect(shownVideo.MediaType == "video")
    #expect(shownVideo.MediaCaption == nil)
    #expect(video.isVideo)
    #expect(video.previewText == "video-1.mp4")
    #expect(WhatsAppPendingMessage.mediaType(of: "clip.MOV") == "video")
    #expect(WhatsAppPendingMessage.mediaType(of: "notes.pdf") == "document")
}

@Test func inboundMediaPollAndLocationMessagesCountAsReadBoundaries() throws {
    let rows: [[String: Any]] = [
        ["ChatJID": "1@g.us", "MsgID": "photo-1", "SenderName": "Noor", "SenderJID": "1@lid",
         "FromMe": false, "Text": "", "DisplayText": "(message)", "MediaType": "image", "Revoked": false, "DeletedForMe": false],
        ["ChatJID": "1@g.us", "MsgID": "poll-1", "SenderName": "Noor", "SenderJID": "1@lid",
         "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "",
         "BananaPoll": ["question": "Lunch?", "options": ["Tacos", "Sushi"], "limit": 1, "ballots": [:], "incomplete": false],
         "Revoked": false, "DeletedForMe": false],
        ["ChatJID": "1@g.us", "MsgID": "loc-1", "SenderName": "Noor", "SenderJID": "1@lid",
         "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "",
         "BananaLocation": ["latitude": 40.74, "longitude": -74.0, "name": "Chelsea", "address": "", "live": false],
         "Revoked": false, "DeletedForMe": false],
        ["ChatJID": "1@g.us", "MsgID": "empty-1", "SenderName": "Noor", "SenderJID": "1@lid",
         "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "", "Revoked": false, "DeletedForMe": false],
    ]
    let page = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    #expect(try WhatsAppInbox.records(page).filter(\.isInboundReadBoundary).map(\.id) == ["photo-1", "poll-1", "loc-1"])
}

@Test func mediaDisplayNeverProducesAnEmptyFilenameLabel() throws {
    func decode(_ payload: [String: Any]) throws -> WhatsAppText {
        var full = payload
        full["Revoked"] = false
        full["DeletedForMe"] = false
        let data = try JSONSerialization.data(withJSONObject: full)
        return try JSONDecoder().decode(WhatsAppText.self, from: data)
    }
    let emptyAudio = try decode(["ChatJID": "1@g.us", "MsgID": "a1", "SenderName": "Noor", "SenderJID": "1@lid",
                                 "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "audio", "Filename": "", "MimeType": "audio/ogg"])
    #expect(emptyAudio.mediaDisplay.title == "Voice message")
    #expect(emptyAudio.mediaDisplay.symbol == "waveform")

    let emptyDoc = try decode(["ChatJID": "1@g.us", "MsgID": "d1", "SenderName": "Noor", "SenderJID": "1@lid",
                               "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "document", "Filename": "  ", "MimeType": "application/pdf"])
    #expect(emptyDoc.mediaDisplay.title == "Document")
    #expect(emptyDoc.mediaDisplay.symbol == "doc")

    let namedDoc = try decode(["ChatJID": "1@g.us", "MsgID": "d2", "SenderName": "Noor", "SenderJID": "1@lid",
                               "FromMe": false, "Text": "", "DisplayText": "", "MediaType": "document", "Filename": "agenda.pdf", "MimeType": "application/pdf"])
    #expect(namedDoc.mediaDisplay.title == "agenda.pdf")
}

@Test func quotesPreserveTargetMessageIDAndChatItemsMatchSingleAndAlbumMessages() throws {
    let rows: [[String: Any]] = [
        ["ChatJID": "1@g.us", "MsgID": "orig-1", "SenderName": "Sam", "SenderJID": "2@lid",
         "FromMe": false, "Text": "Meet at noon", "DisplayText": "Meet at noon", "MediaType": "",
         "Revoked": false, "DeletedForMe": false, "Timestamp": "2026-12-16T10:00:00Z"],
        ["ChatJID": "1@g.us", "MsgID": "reply-1", "SenderName": "Noor", "SenderJID": "1@lid",
         "FromMe": false, "Text": "Sounds good", "DisplayText": "Sounds good", "MediaType": "",
         "quoted_msg_id": "orig-1", "quoted_sender_jid": "2@lid",
         "Revoked": false, "DeletedForMe": false, "Timestamp": "2026-12-16T10:01:00Z"],
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let timeline = WhatsAppInbox.timeline(records: try WhatsAppInbox.records(data), cursor: nil, in: "1@g.us", names: WhatsAppNames())
    let reply = try #require(timeline.messages.first(where: { $0.id == "reply-1" }))
    #expect(timeline.quotes[reply.id]?.messageID == "orig-1")

    let items = WhatsAppInbox.chatItems(timeline.messages, names: WhatsAppNames())
    #expect(items.contains(where: { $0.contains(messageID: "orig-1") }))
    #expect(items.contains(where: { $0.contains(messageID: "reply-1") }))
    #expect(!items.contains(where: { $0.contains(messageID: "missing-99") }))
}


@Test func inspectorUsesCanonicalParticipantsAndExcludesStickersAndDuplicatePhotos() throws {
    var names = WhatsAppNames()
    try names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"123@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
    let roster = WhatsAppInspectorContent.members(["456@lid", "123@s.whatsapp.net", "789@lid", "1@g.us", ""], names: names)
    #expect(Set(roster) == [names.key("456@lid"), "789@lid"])

    func media(_ id: String, type: String, file: String, kind: String = "") -> [String: Any] {
        ["MsgID": id, "ChatJID": "1@g.us", "SenderJID": "456@lid", "SenderName": "",
         "Text": "", "DisplayText": "", "MediaType": type, "Filename": file, "PayloadKind": kind,
         "FromMe": false, "Revoked": false, "DeletedForMe": false]
    }
    let photo = media("original", type: "image", file: "original.jpg")
    let sticker = media("sticker", type: "sticker", file: "reaction.webp")
    let webPhoto = media("web", type: "image", file: "group.webp")
    let duplicate = media("copy", type: "image", file: "original-hd.jpg", kind: "dualUpload:original")
    let records = try WhatsAppInbox.records(JSONSerialization.data(withJSONObject: [
        "success": true, "data": ["messages": [photo, duplicate, photo, sticker, webPhoto]]
    ]))
    #expect(records[3].isSticker)
    #expect(!records[3].isPhoto)
    #expect(WhatsAppInspectorContent.recentPhotos(records).map(\.id) == ["web", "original"])
    #expect(WhatsAppInspectorContent.recentPhotos([records[1]]).map(\.id) == ["copy"])
}
