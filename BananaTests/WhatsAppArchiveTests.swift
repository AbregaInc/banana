import GRDB
import XCTest

final class WhatsAppArchiveTests: XCTestCase {
    private typealias Archive = WhatsAppPeerArchive

    private let owner = "15550001111@s.whatsapp.net"
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "whatsapp-archive-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func store(_ name: String, devices: [String] = [], receiver: String? = nil) throws -> Archive {
        let directory = root.appending(path: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DatabaseQueue(path: directory.appending(path: "session.db").path).write { db in
            try db.execute(sql: "CREATE TABLE whatsmeow_device(jid TEXT PRIMARY KEY)")
            for jid in devices { try db.execute(sql: "INSERT INTO whatsmeow_device VALUES(?)", arguments: [jid]) }
        }
        try DatabaseQueue(path: directory.appending(path: "wacli.db").path).write { db in
            try db.execute(sql: "CREATE TABLE retrieval_state(id INTEGER PRIMARY KEY,store_id TEXT); INSERT INTO retrieval_state VALUES(1,?)", arguments: [name])
            try db.execute(sql: "CREATE TABLE chats(jid TEXT PRIMARY KEY,kind TEXT,name TEXT,archived INTEGER NOT NULL DEFAULT 0,last_message_ts INTEGER)")
            try db.execute(sql: "CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id))")
            try db.execute(sql: """
                CREATE TABLE messages(rowid INTEGER PRIMARY KEY AUTOINCREMENT,chat_jid TEXT,msg_id TEXT,ts INTEGER,from_me INTEGER,
                \(Archive.columns.joined(separator: ",")),revoked INTEGER DEFAULT 0,deleted_for_me INTEGER DEFAULT 0,deleted_at INTEGER,payload_purged_at INTEGER,UNIQUE(chat_jid,msg_id));
                CREATE INDEX idx_messages_chat_ts ON messages(chat_jid, ts);
                CREATE INDEX idx_messages_ts ON messages(ts);
                CREATE TABLE change_state(id INTEGER PRIMARY KEY,floor INTEGER NOT NULL DEFAULT 0);
                INSERT INTO change_state(id) VALUES(1);
                CREATE TABLE message_changes(sequence INTEGER PRIMARY KEY AUTOINCREMENT,recorded_at INTEGER NOT NULL,operation TEXT NOT NULL,chat_jid TEXT NOT NULL,msg_id TEXT NOT NULL,new_chat_jid TEXT,new_msg_id TEXT,reason TEXT NOT NULL DEFAULT '',message_ts INTEGER NOT NULL);
                CREATE INDEX message_changes_recorded ON message_changes(recorded_at);
                CREATE TRIGGER journal_insert AFTER INSERT ON messages BEGIN
                INSERT INTO message_changes(recorded_at,operation,chat_jid,msg_id,message_ts) VALUES(CAST(strftime('%s','now') AS INTEGER),'upsert',new.chat_jid,new.msg_id,new.ts); END;
                CREATE TRIGGER journal_update AFTER UPDATE ON messages BEGIN
                INSERT INTO message_changes(recorded_at,operation,chat_jid,msg_id,message_ts) VALUES(CAST(strftime('%s','now') AS INTEGER),CASE WHEN new.deleted_at IS NULL THEN 'upsert' ELSE 'delete' END,new.chat_jid,new.msg_id,new.ts); END;
                CREATE TRIGGER journal_delete AFTER DELETE ON messages BEGIN
                INSERT INTO message_changes(recorded_at,operation,chat_jid,msg_id,message_ts) VALUES(CAST(strftime('%s','now') AS INTEGER),'delete',old.chat_jid,old.msg_id,old.ts); END;
                """)
        }
        return Archive(directory: directory, receiver: receiver)
    }

    private func queue(_ archive: Archive) throws -> DatabaseQueue {
        try DatabaseQueue(path: archive.directory.appending(path: "wacli.db").path)
    }

    private func add(_ ids: ClosedRange<Int>, to archive: Archive, chat: String = "1@g.us", time: (Int) -> Int,
                     revoked: Set<Int> = [], viewOnce: Set<Int> = []) throws {
        try queue(archive).write { db in
            try db.execute(sql: Archive.chatSQL, arguments: [chat, "group", "Example group", false, 0])
            for id in ids {
                try db.execute(sql: "INSERT INTO messages(chat_jid,msg_id,ts,from_me,text,revoked,banana_payload_kind) VALUES(?,?,?,0,?,?,?)",
                               arguments: [chat, String(id), time(id), "Example", revoked.contains(id), viewOnce.contains(id) ? "viewOnce" : ""])
            }
        }
    }

    private func held(_ archive: Archive) throws -> [String] {
        try queue(archive).read { try String.fetchAll($0, sql: "SELECT msg_id FROM messages ORDER BY CAST(msg_id AS INTEGER)") }
    }

    private func texts(_ archive: Archive, matching word: String = "") throws -> [String] {
        try queue(archive).read {
            try String.fetchAll($0, sql: "SELECT msg_id || ':' || text FROM messages WHERE text LIKE ? ORDER BY ts DESC,rowid DESC", arguments: ["%" + word + "%"])
        }
    }

    private func change(_ archive: Archive, _ sql: String) throws {
        try queue(archive).write { try $0.execute(sql: sql) }
    }

    private func desktop(_ archive: Archive) throws -> Archive.Identity {
        let store = try queue(archive).read { try String.fetchOne($0, sql: Archive.identitySQL) }
        return Archive.Identity(owner: owner, store: try XCTUnwrap(store))
    }

    private struct Run {
        var pass: WhatsAppArchivePass
        var steps: [Archive.Request.Step] = []
        var deliveries: [[Archive.Record]] = []
        var removals: [[Archive.Key]] = []
    }

    private struct EarlierRequest: Codable {
        let owner: String
        let store: String?
        let step: Archive.Request.Step
        let walk: Archive.Position?
        let tail: Int64?
    }

    private func run(_ progress: WhatsAppArchiveProgress, from mac: Archive, into phone: Archive, requests: Int = .max,
                     rows: Int? = nil, earlierMac: Bool = false) throws -> Run {
        var result = Run(pass: WhatsAppArchivePass(resuming: progress))
        result.pass.rows = rows
        let local = try phone.identity()
        while result.steps.count < requests, let request = result.pass.next {
            var wire = try JSONEncoder().encode(request)
            if earlierMac { wire = try JSONEncoder().encode(JSONDecoder().decode(EarlierRequest.self, from: wire)) }
            let slice = try mac.slice(JSONDecoder().decode(Archive.Request.self, from: wire), source: desktop(mac))
            let reply = try JSONDecoder().decode(Archive.Slice.self, from: JSONEncoder().encode(slice))
            let change = try result.pass.adopt(reply, answering: request)
            try phone.receive(change.records, removing: change.removed, from: reply.source, into: local, limit: Archive.rows(request.rows))
            result.steps.append(request.step)
            result.deliveries.append(change.records)
            result.removals.append(change.removed)
        }
        return result
    }

    private struct Session {
        var pass: WhatsAppArchivePass
        var order: [String] = []
        var asked: [[String]] = []
    }

    private func sync(_ progress: WhatsAppArchiveProgress, recent plan: [String]?, from mac: Archive, into phone: Archive,
                      pages: Int = WhatsAppArchivePass.requestLimit, recents: Int = .max, older: Bool = false) throws -> Session {
        var session = Session(pass: WhatsAppArchivePass(resuming: progress, recent: plan))
        let local = try phone.identity()
        var taken = 0
        while true {
            if let request = session.pass.recent {
                guard taken < recents else { break }
                taken += 1
                if older {
                    session.pass.declineRecent()
                    session.order.append("declined")
                    continue
                }
                let wire = try JSONDecoder().decode(Archive.RecentRequest.self, from: JSONEncoder().encode(request))
                let reply = try JSONDecoder().decode(Archive.RecentSlice.self, from: JSONEncoder().encode(mac.recent(wire, source: desktop(mac))))
                let change = try session.pass.adopt(reply, answering: request)
                try phone.receive(change.records, removing: change.removed, from: reply.source, into: local,
                                  limit: WhatsAppArchiveRecent.recordsPerReply)
                session.order.append("recent")
                session.asked.append(Array(request.chats.prefix(reply.covered)))
                if session.pass.recentFinished { break }
                continue
            }
            guard session.pass.requests < pages, let request = session.pass.next else { break }
            let slice = try mac.slice(JSONDecoder().decode(Archive.Request.self, from: JSONEncoder().encode(request)), source: desktop(mac))
            let reply = try JSONDecoder().decode(Archive.Slice.self, from: JSONEncoder().encode(slice))
            let change = try session.pass.adopt(reply, answering: request)
            try phone.receive(change.records, removing: change.removed, from: reply.source, into: local)
            session.order.append(request.step.rawValue)
            if session.pass.recentFinished { break }
        }
        return session
    }

    private func count(_ archive: Archive, chat: String) throws -> Int {
        try queue(archive).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM messages WHERE chat_jid=?", arguments: [chat]) ?? 0 }
    }

    private func conversations(_ mac: Archive, _ sizes: [(chat: String, messages: Int, newest: Int)]) throws {
        var next = 1
        for entry in sizes {
            let first = next
            try add(first...(first + entry.messages - 1), to: mac, chat: entry.chat, time: { entry.newest - (first + entry.messages - 1 - $0) })
            next += entry.messages
        }
    }

    func testUnreadChatsLeadThePlanThenTheMostRecentWithinTheWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: Int64 = 86_400_000
        let at = Int64(now.timeIntervalSince1970 * 1_000)
        func chat(_ jid: String, unread: Bool, age: Int64) -> WhatsAppArchiveRecent.Candidate {
            .init(jid: jid, unread: unread, lastMessageMS: at - age)
        }
        let plan = WhatsAppArchiveRecent.plan([
            chat("read-old@g.us", unread: false, age: 8 * day),
            chat("read-today@g.us", unread: false, age: 1_000),
            chat("unread-old@g.us", unread: true, age: 400 * day),
            chat("read-week@g.us", unread: false, age: 7 * day),
            chat("unread-today@g.us", unread: true, age: 2_000),
            chat("read-today@g.us", unread: false, age: 1_000),
            chat("", unread: true, age: 0)
        ], now: now)
        XCTAssertEqual(plan, ["unread-today@g.us", "unread-old@g.us", "read-today@g.us", "read-week@g.us"])
        XCTAssertEqual(WhatsAppArchiveRecent.days, 7)
        XCTAssertEqual(WhatsAppArchiveRecent.depth, 75)
    }

    func testRecentChatsArriveRightAfterTheHeadAndBeforeTheWalkContinues() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try conversations(mac, [("old@g.us", 200, 50_000), ("quiet@g.us", 400, 90_000), ("busy@g.us", 300, 99_000)])
        let first = try sync(WhatsAppArchiveProgress(owner: owner), recent: ["old@g.us", "busy@g.us"], from: mac, into: phone)
        XCTAssertEqual(first.order, ["head", "recent"])
        XCTAssertEqual(first.asked, [["old@g.us", "busy@g.us"]])
        XCTAssertTrue(first.pass.recentFinished)
        XCTAssertTrue(first.pass.more)
        XCTAssertEqual(try count(phone, chat: "old@g.us"), WhatsAppArchiveRecent.depth)
        XCTAssertEqual(try count(phone, chat: "busy@g.us"), WhatsAppArchiveRecent.depth)
        XCTAssertEqual(try count(phone, chat: "quiet@g.us"), 0)
        let newest = try queue(phone).read { try String.fetchAll($0, sql: "SELECT msg_id FROM messages WHERE chat_jid='old@g.us' ORDER BY ts DESC LIMIT 2") }
        XCTAssertEqual(newest, ["200", "199"])
        let planned = try XCTUnwrap(first.pass.progress.sources["desktop"]?.recent)
        XCTAssertEqual(planned, .init(pending: [], chats: 2, delivered: 2 * WhatsAppArchiveRecent.depth))

        let second = try sync(first.pass.progress, recent: ["quiet@g.us"], from: mac, into: phone)
        XCTAssertFalse(second.order.contains("recent"))
        XCTAssertEqual(second.order.first, "tail")
        XCTAssertEqual(second.pass.progress.sources["desktop"]?.recent, planned)
    }

    func testTheRecentPhaseThenTheWalkHoldEveryMessageOnceWithTheWalkPositionUntouched() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        let plain = try store("plain", receiver: owner)
        try conversations(mac, [("old@g.us", 120, 5_000), ("busy@g.us", 150, 9_000)])
        let head = try sync(WhatsAppArchiveProgress(owner: owner), recent: nil, from: mac, into: plain, pages: 1)
        let both = try sync(WhatsAppArchiveProgress(owner: owner), recent: ["old@g.us", "busy@g.us"], from: mac, into: phone)
        XCTAssertEqual(both.pass.progress.sources["desktop"]?.walk, head.pass.progress.sources["desktop"]?.walk)
        XCTAssertEqual(both.pass.progress.sources["desktop"]?.tail, head.pass.progress.sources["desktop"]?.tail)
        XCTAssertEqual(both.pass.progress.delivered, head.pass.progress.delivered)

        var progress = both.pass.progress
        for _ in 0..<50 {
            let step = try sync(progress, recent: ["old@g.us", "busy@g.us"], from: mac, into: phone)
            progress = step.pass.progress
            if !step.pass.more { break }
        }
        XCTAssertTrue(progress.caughtUp)
        let walked = try finish(head.pass.progress, from: mac, into: plain)
        XCTAssertEqual(try held(phone), (1...270).map(String.init))
        XCTAssertEqual(try held(phone), try held(plain))
        XCTAssertEqual(progress.sources["desktop"]?.walk, walked.sources["desktop"]?.walk)
        let copies = try queue(phone).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM messages") }
        XCTAssertEqual(copies, 270)
    }

    func testAnInterruptedRecentPhaseResumesWithTheChatsStillPending() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        let chats = (1...9).map { "chat\($0)@g.us" }
        try conversations(mac, chats.enumerated().map { ($0.element, 80, 10_000 + $0.offset * 100) })
        let first = try sync(WhatsAppArchiveProgress(owner: owner), recent: chats, from: mac, into: phone, recents: 1)
        XCTAssertEqual(first.order, ["head", "recent"])
        XCTAssertEqual(first.asked, [Array(chats.prefix(4))])
        XCTAssertEqual(first.pass.progress.sources["desktop"]?.recent?.pending, Array(chats.dropFirst(4)))
        XCTAssertFalse(first.pass.recentFinished)
        XCTAssertNil(first.pass.next)

        let file = WhatsAppArchiveProgress.file(in: root)
        try first.pass.progress.save(file)
        let saved = try XCTUnwrap(WhatsAppArchiveProgress.load(file))
        let later = try sync(saved, recent: ["chat9@g.us"], from: mac, into: phone)
        XCTAssertEqual(later.order, ["recent", "recent"])
        XCTAssertEqual(later.asked.flatMap { $0 }, Array(chats.dropFirst(4)))
        XCTAssertTrue(later.pass.recentFinished)
        for chat in chats { XCTAssertEqual(try count(phone, chat: chat), WhatsAppArchiveRecent.depth, chat) }
        XCTAssertEqual(later.pass.progress.sources["desktop"]?.recent, .init(pending: [], chats: 9, delivered: 9 * WhatsAppArchiveRecent.depth))
    }

    func testRepeatingARecentReplyKeepsOneCopyAndAnswersOnlyWholeChats() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try conversations(mac, [("a@g.us", 80, 1_000), ("b@g.us", 10, 2_000), ("c@g.us", 1, 3_000)])
        try change(mac, "UPDATE messages SET revoked=1 WHERE msg_id='80'")
        let request = Archive.RecentRequest(owner: owner, store: "desktop", chats: ["a@g.us", "missing@g.us", "b@g.us", "c@g.us"], depth: 500)
        let slice = try mac.recent(request, source: desktop(mac))
        XCTAssertEqual(slice.covered, 4)
        XCTAssertEqual(slice.records.count, WhatsAppArchiveRecent.depth - 1 + 10 + 1)
        XCTAssertEqual(slice.removed, [Archive.Key(chat: "a@g.us", id: "80")])
        let local = try phone.identity()
        for _ in 0..<2 {
            try phone.receive(slice.records, removing: slice.removed ?? [], from: slice.source, into: local,
                              limit: WhatsAppArchiveRecent.recordsPerReply)
        }
        XCTAssertEqual(try held(phone).count, slice.records.count)
        XCTAssertThrowsError(try phone.receive(slice.records, removing: [], from: slice.source, into: local))

        try change(mac, "UPDATE messages SET text='\(String(repeating: "x", count: 9_000))' WHERE chat_jid IN ('a@g.us','b@g.us')")
        let heavy = try mac.recent(request, source: desktop(mac))
        XCTAssertEqual(heavy.covered, 2)
        XCTAssertLessThan(heavy.records.count, WhatsAppArchiveRecent.depth)
        XCTAssertEqual(heavy.records.first?.id, "79")
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(heavy).count, 2 * Archive.pageBytes)
    }

    func testARecentReplyIsRefusedForAnotherAccountAStrayChatOrNoProgress() throws {
        let mac = try store("desktop")
        try conversations(mac, [("a@g.us", 30, 1_000), ("b@g.us", 30, 2_000)])
        let source = try desktop(mac)
        XCTAssertThrowsError(try mac.recent(.init(owner: "15550002222@s.whatsapp.net", store: nil, chats: ["a@g.us"], depth: 10), source: source))
        XCTAssertThrowsError(try mac.recent(.init(owner: owner, store: nil, chats: [], depth: 10), source: source))
        XCTAssertEqual(try mac.recent(.init(owner: owner, store: "laptop", chats: ["a@g.us"], depth: 10), source: source).covered, 0)

        var progress = WhatsAppArchiveProgress(owner: owner)
        progress.current = "desktop"
        progress.sources["desktop"] = .init(tail: 60, walk: .init(time: 2_000, row: 60), walked: false)
        var pass = WhatsAppArchivePass(resuming: progress, recent: ["a@g.us", "b@g.us"])
        let request = try XCTUnwrap(pass.recent)
        XCTAssertEqual(request, .init(owner: owner, store: "desktop", chats: ["a@g.us", "b@g.us"], depth: WhatsAppArchiveRecent.depth))
        let record = try XCTUnwrap(try mac.recent(.init(owner: owner, store: nil, chats: ["b@g.us"], depth: 1), source: source).records.first)
        XCTAssertThrowsError(try pass.adopt(.init(source: .init(owner: "15550002222@s.whatsapp.net", store: "desktop"), records: [], covered: 1), answering: request))
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [], covered: 0), answering: request))
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [], covered: 3), answering: request))
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [record], covered: 1), answering: request))
        _ = try pass.adopt(.init(source: source, records: [record], covered: 2), answering: request)
        XCTAssertTrue(pass.recentFinished)
        XCTAssertNil(pass.recent)
        XCTAssertEqual(pass.next?.step, .tail)
    }

    func testAMacOnAnEarlierBuildDeclinesAndTheWalkGoesOnAsBefore() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try conversations(mac, [("old@g.us", 120, 5_000), ("busy@g.us", 150, 9_000)])
        let pass = try sync(WhatsAppArchiveProgress(owner: owner), recent: ["old@g.us"], from: mac, into: phone, older: true)
        XCTAssertEqual(pass.order.prefix(3), ["head", "declined", "walk"])
        XCTAssertTrue(pass.pass.recentDeclined)
        XCTAssertEqual(pass.pass.progress.sources["desktop"]?.recent?.pending, ["old@g.us"])

        let plain = try finish(pass.pass.progress, from: mac, into: phone)
        XCTAssertTrue(plain.caughtUp)
        XCTAssertEqual(try held(phone), (1...270).map(String.init))
        let updated = WhatsAppArchivePass(resuming: plain, recent: ["old@g.us"])
        XCTAssertNil(updated.recent)
        XCTAssertEqual(updated.next?.step, .tail)
        XCTAssertEqual(updated.progress.sources["desktop"]?.recent?.pending, [])
    }

    func testAnArchiveThatFitsTheHeadOrAnEarlierProgressFileNeedsNoRecentPhase() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try conversations(mac, [("a@g.us", 10, 1_000)])
        let small = try sync(WhatsAppArchiveProgress(owner: owner), recent: ["a@g.us"], from: mac, into: phone)
        XCTAssertEqual(small.order, ["head"])
        XCTAssertTrue(small.pass.recentFinished)
        XCTAssertEqual(small.pass.progress.sources["desktop"]?.recent, .init(pending: [], chats: 0))

        let earlier = Data(#"{"owner":"15550001111@s.whatsapp.net","current":"desktop","sources":{"desktop":{"tail":9,"walk":{"time":4,"row":2},"walked":false}},"delivered":7}"#.utf8)
        let progress = try JSONDecoder().decode(WhatsAppArchiveProgress.self, from: earlier)
        XCTAssertNil(progress.sources["desktop"]?.recent)
        let pass = WhatsAppArchivePass(resuming: progress, recent: ["a@g.us"])
        XCTAssertEqual(pass.recent?.chats, ["a@g.us"])
        XCTAssertEqual(Archive.RecentRequest.operation, "whatsapp.archive.recent.v1")
        let wire = try JSONDecoder().decode(Archive.RecentSlice.self, from: Data(#"{"source":{"owner":"15550001111@s.whatsapp.net","store":"desktop"},"records":[],"covered":1,"later":true}"#.utf8))
        XCTAssertNil(wire.removed)
    }

    private func finish(_ progress: WhatsAppArchiveProgress, from mac: Archive, into phone: Archive) throws -> WhatsAppArchiveProgress {
        var progress = progress
        for _ in 0..<50 {
            let result = try run(progress, from: mac, into: phone)
            progress = result.pass.progress
            if !result.pass.more { return progress }
        }
        XCTFail("the walk never caught up")
        return progress
    }

    func testAPhoneWithoutASessionTakesItsIdentityFromTheRelayOwner() throws {
        let phone = try store("phone", receiver: owner)
        XCTAssertEqual(try phone.identity(), Archive.Identity(owner: owner, store: "phone"))
        XCTAssertEqual(try phone.linkedDevices(), 0)
        XCTAssertFalse(try phone.holdsMessages())

        let linked = try store("linked", devices: ["15550001111:7@s.whatsapp.net"], receiver: owner)
        XCTAssertThrowsError(try linked.identity())
        XCTAssertEqual(try linked.linkedDevices(), 1)

        let folder = try store("folder", receiver: "desktop-account")
        XCTAssertThrowsError(try folder.identity())
        XCTAssertEqual(try Archive(directory: root.appending(path: "missing")).linkedDevices(), 0)
    }

    func testTheNewestMessagesArriveFirstAndTheWalkReachesTheOldest() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...40, to: mac, time: { 1_000 + $0 })
        try add(41...70, to: mac, chat: "2@g.us", time: { 500 + $0 })
        try add(71...80, to: mac, time: { 2_000 + $0 })

        let first = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, requests: 1)
        XCTAssertEqual(first.steps, [.head])
        XCTAssertEqual(first.deliveries[0].map(\.id), (Array(27...40) + Array(71...80)).reversed().map(String.init))
        XCTAssertEqual(first.pass.progress.sources["desktop"]?.tail, 80)
        XCTAssertEqual(first.pass.progress.current, "desktop")
        XCTAssertTrue(first.pass.more)

        let rest = try run(first.pass.progress, from: mac, into: phone)
        XCTAssertEqual(rest.steps.first, .tail)
        XCTAssertTrue(rest.steps.dropFirst().allSatisfy { $0 == .walk })
        let times = (first.deliveries + rest.deliveries).joined().map(\.time)
        XCTAssertEqual(times, times.sorted(by: >))
        XCTAssertFalse(rest.pass.more)
        XCTAssertTrue(rest.pass.progress.caughtUp)
        XCTAssertEqual(try held(phone), (1...80).map(String.init))
        XCTAssertEqual(rest.pass.progress.delivered, 80)
    }

    func testAnEmptyMacArchiveIsCaughtUpAfterTheHead() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        let result = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertEqual(result.steps, [.head])
        XCTAssertTrue(result.pass.progress.caughtUp)
        XCTAssertFalse(result.pass.more)
        XCTAssertEqual(result.pass.progress.sources["desktop"]?.tail, 0)
    }

    func testASavedPositionResumesTheWalkWithoutStartingOver() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...100, to: mac, time: { $0 })
        let file = WhatsAppArchiveProgress.file(in: phone.directory)
        XCTAssertNil(WhatsAppArchiveProgress.load(file))

        let begun = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, requests: 2)
        XCTAssertEqual(begun.steps, [.head, .walk])
        try begun.pass.progress.save(file)
        XCTAssertEqual(try held(phone).count, 48)

        let saved = try XCTUnwrap(WhatsAppArchiveProgress.load(file))
        XCTAssertEqual(saved, begun.pass.progress)
        XCTAssertEqual(saved.sources["desktop"]?.walk, Archive.Position(time: 53, row: 53))
        let resumed = try run(saved, from: mac, into: phone)
        XCTAssertEqual(resumed.steps.first, .tail)
        XCTAssertFalse(resumed.steps.contains(.head))
        XCTAssertEqual(resumed.deliveries.joined().first?.id, "52")
        XCTAssertEqual(try held(phone), (1...100).map(String.init))
        XCTAssertTrue(resumed.pass.progress.caughtUp)
    }

    func testReturningToAMacResumesItsWalkAfterAnotherMacAnswered() throws {
        let first = try store("desktop")
        let second = try store("laptop")
        let phone = try store("phone", receiver: owner)
        try add(1...100, to: first, time: { $0 })
        try add(1...60, to: second, time: { $0 })
        try add(101...110, to: second, time: { $0 })

        let begun = try run(WhatsAppArchiveProgress(owner: owner), from: first, into: phone, requests: 2)
        XCTAssertEqual(begun.pass.progress.sources["desktop"]?.walk, Archive.Position(time: 53, row: 53))

        let other = try run(begun.pass.progress, from: second, into: phone, requests: 3)
        XCTAssertEqual(other.steps, [.tail, .head, .walk])
        XCTAssertTrue(other.pass.switched)
        XCTAssertFalse(other.pass.restarted)
        XCTAssertEqual(other.deliveries[0].count, 0)
        XCTAssertEqual(other.pass.progress.current, "laptop")
        XCTAssertEqual(other.pass.progress.sources["desktop"], begun.pass.progress.sources["desktop"])
        XCTAssertEqual(other.deliveries[1].first?.id, "110")

        let back = try run(other.pass.progress, from: first, into: phone)
        XCTAssertFalse(back.steps.contains(.head))
        XCTAssertEqual(back.steps.prefix(3), [.tail, .tail, .walk])
        XCTAssertEqual(back.deliveries.joined().first?.id, "52")
        XCTAssertTrue(back.pass.progress.caughtUp)
        XCTAssertEqual(back.pass.progress.sources["laptop"], other.pass.progress.sources["laptop"])

        let again = try run(back.pass.progress, from: second, into: phone)
        XCTAssertFalse(again.steps.contains(.head))
        XCTAssertTrue(again.pass.progress.complete)
        XCTAssertEqual(try held(phone), (1...110).map(String.init))
    }

    func testAnEditedMessageConvergesOnThePhone() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertEqual(try texts(phone, matching: "Example").count, 30)

        try change(mac, "UPDATE messages SET text='Corrected',edited=1 WHERE msg_id='7'")
        let later = try run(caught, from: mac, into: phone)
        XCTAssertEqual(later.steps, [.tail])
        XCTAssertEqual(later.deliveries[0].map(\.id), ["7"])
        XCTAssertEqual(try texts(phone, matching: "Corrected"), ["7:Corrected"])
        XCTAssertEqual(try held(phone).count, 30)
        let position = try queue(phone).read { try Int.fetchOne($0, sql: "SELECT rowid FROM messages WHERE msg_id='7'") }
        XCTAssertEqual(position, 24)
    }

    func testARevokedMessageLeavesHistoryAndSearchOnThePhone() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        try change(mac, "UPDATE messages SET text='Secret plan' WHERE msg_id='30'")
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertEqual(try texts(phone, matching: "Secret"), ["30:Secret plan"])

        try change(mac, "UPDATE messages SET revoked=1 WHERE msg_id='30'")
        try change(mac, "UPDATE messages SET deleted_for_me=1 WHERE msg_id='29'")
        try change(mac, "DELETE FROM messages WHERE msg_id='28'")
        let later = try run(caught, from: mac, into: phone)
        XCTAssertEqual(later.removals[0].map(\.id), ["30", "29", "28"])
        XCTAssertEqual(try texts(phone, matching: "Secret"), [])
        XCTAssertEqual(try texts(phone).first, "27:Example")
        XCTAssertEqual(try held(phone), (1...27).map(String.init))
        let latest = try queue(phone).read { try Int.fetchOne($0, sql: "SELECT last_message_ts FROM chats WHERE jid='1@g.us'") }
        XCTAssertEqual(latest, 27)
    }

    func testRepeatingAChangePageChangesNothingMore() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...10, to: mac, time: { $0 })
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        try change(mac, "UPDATE messages SET text='Corrected' WHERE msg_id='4'")
        try change(mac, "UPDATE messages SET text='Corrected again' WHERE msg_id='4'")
        try change(mac, "UPDATE messages SET revoked=1 WHERE msg_id='5'")
        let tail = try XCTUnwrap(caught.sources["desktop"]?.tail)
        let request = Archive.Request(owner: owner, store: "desktop", step: .tail, walk: nil, tail: tail)
        let slice = try mac.slice(request, source: desktop(mac))
        XCTAssertEqual(slice.records.map(\.id), ["4"])
        XCTAssertEqual(slice.removed?.map(\.id), ["5"])
        let local = try phone.identity()
        try phone.receive(slice.records, removing: slice.removed ?? [], from: slice.source, into: local)
        let once = try texts(phone)
        try phone.receive(slice.records, removing: slice.removed ?? [], from: slice.source, into: local)
        XCTAssertEqual(try texts(phone), once)
        XCTAssertEqual(once.count, 9)
        XCTAssertTrue(once.contains("4:Corrected again"))
    }

    func testAMessageThatChangedIdentityIsReplacedOnThePhone() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...5, to: mac, time: { $0 })
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        try change(mac, "DROP TRIGGER journal_update")
        try change(mac, "UPDATE messages SET msg_id='moved' WHERE msg_id='3'")
        try change(mac, "INSERT INTO message_changes(recorded_at,operation,chat_jid,msg_id,new_chat_jid,new_msg_id,message_ts) VALUES(CAST(strftime('%s','now') AS INTEGER),'identity_move','1@g.us','3','1@g.us','moved',3)")
        let later = try run(caught, from: mac, into: phone)
        XCTAssertEqual(later.removals[0].map(\.id), ["3"])
        XCTAssertEqual(later.deliveries[0].map(\.id), ["moved"])
        XCTAssertEqual(try texts(phone).count, 5)
        XCTAssertEqual(try texts(phone).filter { $0.hasPrefix("3:") }, [])
    }

    func testAnExpiredChangePositionWalksThatMacAgainAndRemovesWhatItWithholds() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        try change(mac, "UPDATE messages SET revoked=1 WHERE msg_id='9'")
        try change(mac, "UPDATE messages SET text='Corrected' WHERE msg_id='8'")
        try change(mac, "DELETE FROM message_changes; UPDATE change_state SET floor=32 WHERE id=1")

        let expired = try run(caught, from: mac, into: phone, requests: 2)
        XCTAssertEqual(expired.steps, [.tail, .head])
        XCTAssertTrue(expired.pass.restarted)
        let done = try finish(expired.pass.progress, from: mac, into: phone)
        XCTAssertTrue(done.caughtUp)
        XCTAssertEqual(try held(phone), (1...30).filter { $0 != 9 }.map(String.init))
        XCTAssertEqual(try texts(phone, matching: "Corrected"), ["8:Corrected"])

        let aged = try store("aged")
        try add(1...3, to: aged, time: { $0 })
        let early = Archive.Request(owner: owner, store: "aged", step: .tail, walk: nil, tail: 1)
        XCTAssertNil(try aged.slice(early, source: desktop(aged)).stale)
        XCTAssertEqual(try aged.slice(early, source: desktop(aged), now: Date(timeIntervalSinceNow: 40 * 24 * 60 * 60)).stale, true)
        let beyond = Archive.Request(owner: owner, store: "aged", step: .tail, walk: nil, tail: 9)
        XCTAssertEqual(try aged.slice(beyond, source: desktop(aged)).stale, true)
    }

    func testAMacWithoutAChangeJournalDeclines() throws {
        let mac = try store("desktop")
        try add(1...3, to: mac, time: { $0 })
        try change(mac, "DROP TRIGGER journal_insert; DROP TRIGGER journal_update; DROP TRIGGER journal_delete; DROP TABLE message_changes")
        XCTAssertThrowsError(try mac.slice(.init(owner: owner, store: nil, step: .head, walk: nil, tail: nil), source: desktop(mac)))
    }

    func testAnEmptyDirectoryIsNotAnArchiveUntilTheConnectorOpensIt() throws {
        let empty = root.appending(path: "fresh")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let nothing = Archive(directory: empty, receiver: owner)
        XCTAssertEqual(try nothing.linkedDevices(), 0)
        XCTAssertThrowsError(try nothing.identity())
        XCTAssertThrowsError(try nothing.holdsMessages())
        XCTAssertNil(WhatsAppArchiveProgress.load(WhatsAppArchiveProgress.file(in: empty)))

        let opened = try store("opened", receiver: owner)
        try FileManager.default.removeItem(at: opened.directory.appending(path: "session.db"))
        XCTAssertEqual(try opened.identity(), Archive.Identity(owner: owner, store: "opened"))
        try DatabaseQueue(path: opened.directory.appending(path: "session.db").path).write { try $0.execute(sql: "CREATE TABLE other(id INTEGER)") }
        XCTAssertEqual(try opened.linkedDevices(), 0)
        XCTAssertEqual(try opened.identity().store, "opened")

        let mac = try store("desktop")
        try add(1...30, to: mac, time: { $0 })
        let done = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: opened)
        XCTAssertTrue(done.caughtUp)
        XCTAssertEqual(try held(opened).count, 30)
    }

    func testLinkingAnotherAccountRemovesOnlyWhatWasCopiedBeforeTheLink() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        try add(31...40, to: mac, chat: "2@g.us", time: { $0 })
        _ = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        let through = try phone.highestRow()
        XCTAssertEqual(through, 40)
        try add(41...45, to: phone, time: { $0 })
        try add(46...47, to: phone, chat: "3@g.us", time: { $0 })

        try phone.removeCopied(through: through)
        XCTAssertEqual(try held(phone), (41...47).map(String.init))
        let chats = try queue(phone).read { try String.fetchAll($0, sql: "SELECT jid FROM chats ORDER BY jid") }
        XCTAssertEqual(chats, ["1@g.us", "3@g.us"])
        try phone.removeCopied(through: through)
        XCTAssertEqual(try held(phone).count, 7)
    }

    func testTheWalkIsFastOnlyOnTheLocalNetwork() {
        let local = WhatsAppArchivePace(local: true)
        XCTAssertEqual(local, .fast)
        XCTAssertEqual(local.requests, WhatsAppArchivePass.requestLimit)
        XCTAssertEqual(local.rows, Archive.largePageRecords)
        XCTAssertEqual(local.pause(more: true), 0)
        XCTAssertEqual(local.pause(more: false), 60)
        let away = WhatsAppArchivePace(local: false)
        XCTAssertEqual(away, .gentle)
        XCTAssertEqual(away.requests, 1)
        XCTAssertNil(away.rows)
        XCTAssertEqual(Archive.rows(away.rows), 24)
        XCTAssertEqual(away.pause(more: true), 5)
        XCTAssertEqual(away.pause(more: false), 60)
        XCTAssertEqual(WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner)).next?.step, .head)
    }

    func testALocalWalkFillsEachReplyUpToTheByteCap() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...3_000, to: mac, time: { $0 })
        let short = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, rows: Archive.largePageRecords)
        XCTAssertEqual(short.steps, [.head, .walk])
        XCTAssertEqual(short.deliveries.map(\.count), [Archive.largePageRecords, 1_000])
        XCTAssertTrue(short.pass.progress.caughtUp)
        XCTAssertEqual(try held(phone).count, 3_000)

        try change(mac, "UPDATE messages SET text=printf('%.*c',4000,'x')")
        let wide = try store("wide", receiver: owner)
        var progress = WhatsAppArchiveProgress(owner: owner)
        var pages: [[Archive.Record]] = []
        for _ in 0..<4 where !progress.caughtUp {
            let pass = try run(progress, from: mac, into: wide, rows: Archive.largePageRecords)
            progress = pass.pass.progress
            pages += zip(pass.steps, pass.deliveries).filter { $0.0 != .tail }.map(\.1)
        }
        XCTAssertTrue(progress.caughtUp)
        XCTAssertTrue((100...130).contains(pages[0].count), "\(pages[0].count)")
        XCTAssertEqual(pages.count, (3_000 + pages[0].count - 1) / pages[0].count)
        for page in pages {
            XCTAssertLessThanOrEqual(try page.reduce(0) { try $0 + JSONEncoder().encode($1).count }, Archive.pageBytes)
        }
        XCTAssertEqual(try held(wide).count, 3_000)
    }

    func testAMacOnAnEarlierBuildAnswersItsOwnPageSizeAndTheWalkCompletes() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...100, to: mac, time: { $0 })
        let walk = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, rows: Archive.largePageRecords, earlierMac: true)
        XCTAssertEqual(walk.deliveries.map(\.count), [24, 24, 24, 24, 4])
        XCTAssertTrue(walk.pass.progress.caughtUp)
        XCTAssertEqual(try held(phone).count, 100)
    }

    func testAReplyLargerThanThePageAskedForIsRefused() throws {
        let mac = try store("desktop")
        try add(1...100, to: mac, time: { $0 })
        let source = try desktop(mac)
        let large = try mac.slice(.init(owner: owner, store: nil, step: .head, walk: nil, tail: nil, rows: 60), source: source)
        XCTAssertEqual(large.records.count, 60)
        var small = WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner))
        XCTAssertThrowsError(try small.adopt(large, answering: try XCTUnwrap(small.next)))
        var asked = WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner))
        asked.rows = 60
        XCTAssertEqual(try asked.adopt(large, answering: try XCTUnwrap(asked.next)).records.count, 60)
        let phone = try store("phone", receiver: owner)
        XCTAssertThrowsError(try phone.receive(large.records, removing: [], from: source, into: try phone.identity()))
        let capped = try mac.slice(.init(owner: owner, store: nil, step: .head, walk: nil, tail: nil, rows: 1_000_000), source: source)
        XCTAssertEqual(capped.records.count, 100)
        XCTAssertEqual(Archive.rows(1_000_000), Archive.largePageRecords)
        XCTAssertEqual(Archive.rows(0), 1)
    }

    func testAFailedPassIsTriedAgainSoonThenEverLessOftenUpToTheIdlePause() {
        XCTAssertEqual((1...7).map(WhatsAppArchivePace.retry), [5, 10, 20, 40, 60, 60, 60])
        XCTAssertEqual(WhatsAppArchivePace.retry(after: 0), 5)
        XCTAssertEqual(WhatsAppArchivePace.retry(after: .max), WhatsAppArchivePace.idle)
    }

    func testTheWalkLearnsHowMuchIsLeftOncePerPassAndCountsDownBetween() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...100, to: mac, time: { $0 })
        var pass = WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner))
        let source = try desktop(mac)
        var asked: [Bool?] = []
        var left: [Int?] = []
        while let request = pass.next {
            let reply = try JSONDecoder().decode(Archive.Slice.self, from: JSONEncoder().encode(mac.slice(request, source: source)))
            asked.append(request.count)
            _ = try pass.adopt(reply, answering: request)
            left.append(pass.progress.left)
        }
        XCTAssertEqual(asked, [true, nil, nil, nil, nil])
        XCTAssertEqual(left, [76, 52, 28, 4, 0])
        XCTAssertTrue(pass.progress.caughtUp)

        var resumed = WhatsAppArchivePass(resuming: try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, requests: 2).pass.progress)
        XCTAssertEqual(resumed.progress.left, 52)
        let tail = try XCTUnwrap(resumed.next)
        XCTAssertEqual(tail.step, .tail)
        XCTAssertNil(tail.count)
        _ = try resumed.adopt(mac.slice(tail, source: source), answering: tail)
        let walk = try XCTUnwrap(resumed.next)
        XCTAssertEqual(walk.count, true)
        let reply = try mac.slice(walk, source: source)
        XCTAssertEqual(reply.left, 28)

        let earlier = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: try store("other", receiver: owner), earlierMac: true)
        XCTAssertNil(earlier.pass.progress.sources["desktop"]?.left)
        XCTAssertTrue(earlier.pass.progress.caughtUp)
        let saved = try JSONEncoder().encode(EarlierProgress(owner: owner, current: "desktop", sources: ["desktop": .init(tail: 3, walk: .init(time: 9, row: 9), walked: false)], delivered: 24))
        XCTAssertNil(try JSONDecoder().decode(WhatsAppArchiveProgress.self, from: saved).left)
    }

    private struct EarlierProgress: Codable {
        struct Source: Codable {
            var tail: Int64?
            var walk: Archive.Position?
            var walked: Bool
        }
        var owner: String
        var current: String?
        var sources: [String: Source]
        var delivered: Int
    }

    func testTheBackfillLineSaysWhatIsLeftOnlyWhenItIsMeasured() {
        XCTAssertNil(WhatsAppArchiveStatus.line(left: 0, rate: 10, caughtUp: true, paused: false))
        XCTAssertNil(WhatsAppArchiveStatus.line(left: 500, rate: nil, caughtUp: true, paused: true))
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 500, rate: 10, caughtUp: false, paused: true), "Backfill paused")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: nil, rate: 10, caughtUp: false, paused: false), "Backfilling")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 500, rate: nil, caughtUp: false, paused: false), "Backfilling")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 500, rate: 0, caughtUp: false, paused: false), "Backfilling")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 10, rate: 100, caughtUp: false, paused: false), "Backfilling, about 1 min left")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 240_000, rate: 1_000, caughtUp: false, paused: false), "Backfilling, about 4 min left")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 534_000, rate: 100, caughtUp: false, paused: false), "Backfilling, about 89 min left")
        XCTAssertEqual(WhatsAppArchiveStatus.line(left: 720_000, rate: 100, caughtUp: false, paused: false), "Backfilling, about 2 h left")
    }

    func testReceivingTheSamePageTwiceKeepsOneCopy() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        let request = Archive.Request(owner: owner, store: nil, step: .head, walk: nil, tail: nil)
        let slice = try mac.slice(request, source: desktop(mac))
        let local = try phone.identity()
        try phone.receive(slice.records, removing: [], from: slice.source, into: local)
        try phone.receive(slice.records, removing: [], from: slice.source, into: local)
        XCTAssertEqual(try held(phone).count, 24)
        XCTAssertTrue(try phone.holdsMessages())

        _ = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        _ = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertEqual(try held(phone), (1...30).map(String.init))
        let latest = try queue(phone).read { try Int.fetchOne($0, sql: "SELECT last_message_ts FROM chats WHERE jid='1@g.us'") }
        XCTAssertEqual(latest, 30)
    }

    func testMessagesStoredAfterTheHeadArriveThroughTheTailWhateverTheirAge() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...60, to: mac, time: { 1_000 + $0 })
        let caught = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertEqual(caught.sources["desktop"]?.tail, 60)

        try add(61...62, to: mac, time: { 5_000 + $0 })
        try add(63...63, to: mac, time: { _ in 3 })
        let later = try run(caught, from: mac, into: phone)
        XCTAssertEqual(later.steps, [.tail])
        XCTAssertEqual(later.deliveries[0].map(\.id), ["61", "62", "63"])
        XCTAssertEqual(later.pass.progress.sources["desktop"]?.tail, 63)
        XCTAssertFalse(later.pass.more)
        XCTAssertEqual(try held(phone).count, 63)
    }

    func testARecordWithNoContentReachesThePhoneAsStoredSoEveryDeviceClassifiesItAlike() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...2, to: mac, time: { $0 })
        for (id, kind) in [("stored", nil), ("empty", "empty"), ("context", "messageContextInfo")] as [(String, String?)] {
            try queue(mac).write { db in
                try db.execute(sql: "INSERT INTO messages(chat_jid,msg_id,ts,from_me,sender_jid,display_text,banana_payload_kind) VALUES('1@g.us',?,3,0,?,'(message)',?)",
                               arguments: [id, owner, kind])
            }
        }
        let done = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertTrue(done.caughtUp)
        let rows = try queue(phone).read {
            try Row.fetchAll($0, sql: "SELECT msg_id,from_me,sender_jid,text,display_text,media_type,banana_payload_kind FROM messages WHERE ts=3 ORDER BY rowid")
        }
        XCTAssertEqual(Set(rows.map { $0["msg_id"] as String }), ["stored", "empty", "context"])
        for row in rows {
            let id: String = row["msg_id"]
            XCTAssertEqual(row["from_me"] as Int, 0, id)
            XCTAssertEqual(row["sender_jid"] as String?, owner, id)
            XCTAssertNil(row["text"] as String?, id)
            XCTAssertEqual(row["display_text"] as String?, "(message)", id)
            XCTAssertNil(row["media_type"] as String?, id)
            XCTAssertEqual(row["banana_payload_kind"] as String?, ["empty": "empty", "context": "messageContextInfo"][id], id)
        }
    }

    func testWithheldMessagesAreSkippedAndThePositionStillAdvances() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 }, revoked: [30, 12], viewOnce: [29, 3])
        let done = try finish(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone)
        XCTAssertTrue(done.caughtUp)
        XCTAssertEqual(try held(phone), (1...30).filter { ![30, 29, 12, 3].contains($0) }.map(String.init))
        XCTAssertEqual(done.delivered, 26)
    }

    func testOnePassIsBoundedAndReportsMore() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...600, to: mac, time: { $0 })
        let pass = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone).pass
        XCTAssertEqual(pass.requests, WhatsAppArchivePass.requestLimit)
        XCTAssertEqual(pass.delivered, 24 * WhatsAppArchivePass.requestLimit)
        XCTAssertTrue(pass.more)
        XCTAssertNil(pass.next)
        XCTAssertFalse(pass.progress.caughtUp)
    }

    func testAnotherAccountOrAnImpossiblePositionIsRefused() throws {
        let mac = try store("desktop")
        try add(1...60, to: mac, time: { $0 })
        let stranger = Archive.Request(owner: "15550002222@s.whatsapp.net", store: nil, step: .head, walk: nil, tail: nil)
        XCTAssertThrowsError(try mac.slice(stranger, source: desktop(mac)))
        XCTAssertThrowsError(try mac.slice(.init(owner: owner, store: nil, step: .walk, walk: nil, tail: nil), source: desktop(mac)))
        XCTAssertThrowsError(try mac.slice(.init(owner: owner, store: nil, step: .tail, walk: nil, tail: nil), source: desktop(mac)))

        var pass = WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner))
        let head = try XCTUnwrap(pass.next)
        let source = try desktop(mac)
        let other = Archive.Slice(source: .init(owner: "15550002222@s.whatsapp.net", store: "desktop"), records: [], walk: .init(time: 1, row: 1), tail: 1, more: true)
        XCTAssertThrowsError(try pass.adopt(other, answering: head))
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [], walk: nil, tail: nil, more: true), answering: head))
        _ = try pass.adopt(.init(source: source, records: [], walk: .init(time: 40, row: 40), tail: 60, more: true), answering: head)
        XCTAssertEqual(pass.next?.step, .walk)
        let walk = try XCTUnwrap(pass.next)
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [], walk: .init(time: 41, row: 2), tail: nil, more: true), answering: walk))
        XCTAssertThrowsError(try pass.adopt(.init(source: source, records: [], walk: .init(time: 40, row: 40), tail: nil, more: true), answering: walk))
        _ = try pass.adopt(.init(source: source, records: [], walk: .init(time: 40, row: 39), tail: nil, more: false), answering: walk)
        XCTAssertTrue(pass.progress.caughtUp)
    }

    func testEveryArchiveQueryUsesAnIndex() throws {
        let mac = try store("desktop")
        try add(1...30, to: mac, time: { $0 })
        try queue(mac).read { db in
            func plan(_ sql: String, _ arguments: StatementArguments = []) throws -> String {
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
            let head = try plan(Archive.headSQL, [25])
            XCTAssertTrue(head.hasPrefix("SCAN m USING INDEX idx_messages_ts"), head)
            XCTAssertFalse(head.contains("TEMP B-TREE"), head)
            let recent = try plan(Archive.recentSQL, ["1@g.us", 75])
            XCTAssertTrue(recent.contains("SEARCH m USING INDEX idx_messages_chat_ts (chat_jid=?)"), recent)
            XCTAssertTrue(recent.contains("SEARCH c USING INDEX sqlite_autoindex_chats_1 (jid=?)"), recent)
            XCTAssertFalse(recent.contains("TEMP B-TREE"), recent)
            let walk = try plan(Archive.walkSQL, [10, 10, 25])
            XCTAssertTrue(walk.hasPrefix("SEARCH m USING INDEX idx_messages_ts ((ts,rowid)<(?,?))"), walk)
            XCTAssertFalse(walk.contains("TEMP B-TREE"), walk)
            let scan = try plan(Archive.scan, [0])
            XCTAssertTrue(scan.contains("INTEGER PRIMARY KEY"), scan)
            XCTAssertFalse(scan.contains("TEMP B-TREE"), scan)
            let top = try plan(Archive.topSQL)
            XCTAssertFalse(top.contains("SCAN"), top)
            let any = try plan(Archive.anySQL)
            XCTAssertFalse(any.contains("TEMP B-TREE"), any)
            let changes = try plan(Archive.changesSQL, [0, 25])
            XCTAssertTrue(changes.hasPrefix("SEARCH g USING INTEGER PRIMARY KEY (rowid>?)"), changes)
            XCTAssertTrue(changes.contains("SEARCH m USING INDEX sqlite_autoindex_messages_1 (chat_jid=? AND msg_id=?)"), changes)
            XCTAssertFalse(changes.contains("TEMP B-TREE"), changes)
            let left = try plan(Archive.leftSQL, [10, 10])
            XCTAssertTrue(left.hasPrefix("SEARCH m USING COVERING INDEX idx_messages_ts ((ts,rowid)<(?,?))"), left)
            let floor = try plan(Archive.floorSQL, [0])
            XCTAssertTrue(floor.contains("message_changes_recorded"), floor)
            XCTAssertFalse(try plan(Archive.highSQL).contains("SCAN message_changes"))
            for sql in [Archive.removeSQL, Archive.purgeSQL] {
                let lookup = try plan(sql, ["1@g.us", "1"])
                XCTAssertTrue(lookup.contains("USING") && lookup.contains("INDEX"), lookup)
            }
            let latest = try plan(Archive.latestSQL, ["1@g.us"])
            XCTAssertTrue(latest.contains("idx_messages_chat_ts"), latest)
            let copied = try plan(Archive.copiedSQL, [5])
            XCTAssertTrue(copied.contains("INTEGER PRIMARY KEY (rowid<?)"), copied)
            let chats = try plan(Archive.copiedChatsSQL, [5, 5])
            XCTAssertTrue(chats.contains("idx_messages_chat_ts"), chats)
        }
    }

    func testSearchUsesTheArchiveOnceItIsCompleteAndKeepsEachCursorWithItsSource() {
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: nil, archive: true, complete: true), .archive(nil))
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: nil, archive: true, complete: false), .mac(nil))
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: nil, archive: false, complete: true), .mac(nil))
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: "next", archive: true, complete: true), .mac("next"))
        let continued = WhatsAppArchiveSearch.cursor(continuing: "40")
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: continued, archive: true, complete: false), .archive("40"))
        XCTAssertEqual(WhatsAppArchiveSearch.route(cursor: continued, archive: false, complete: false), .nowhere)
        XCTAssertNil(WhatsAppArchiveSearch.cursor(continuing: ""))
        XCTAssertNil(WhatsAppArchiveSearch.cursor(continuing: nil))
    }

    func testAnOlderRequestShapeStillDecodesAndProgressSurvivesAFileRoundTrip() throws {
        let wire = Data(#"{"owner":"15550001111@s.whatsapp.net","step":"head","later":1}"#.utf8)
        let request = try JSONDecoder().decode(Archive.Request.self, from: wire)
        XCTAssertEqual(request, Archive.Request(owner: owner, store: nil, step: .head, walk: nil, tail: nil))
        XCTAssertEqual(Archive.Request.operation, "whatsapp.archive.page.v1")

        var progress = WhatsAppArchiveProgress(owner: owner)
        XCTAssertFalse(progress.started)
        progress.current = "desktop"
        progress.sources["desktop"] = .init(tail: 9, walk: .init(time: 4, row: 2), walked: false)
        progress.sources["laptop"] = .init(tail: 3, walk: .init(time: 1, row: 1), walked: true)
        progress.copiedThrough = 12
        progress.delivered = 7
        let file = WhatsAppArchiveProgress.file(in: root)
        try progress.save(file)
        XCTAssertEqual(WhatsAppArchiveProgress.load(file), progress)
        XCTAssertTrue(progress.started)
        XCTAssertFalse(progress.caughtUp)
        XCTAssertTrue(progress.complete)
        let reply = Data(#"{"source":{"owner":"15550001111@s.whatsapp.net","store":"desktop"},"records":[],"more":false}"#.utf8)
        let slice = try JSONDecoder().decode(Archive.Slice.self, from: reply)
        XCTAssertNil(slice.removed)
        XCTAssertNil(slice.stale)
    }
}
