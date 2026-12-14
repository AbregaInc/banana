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

    private func desktop(_ archive: Archive) throws -> Archive.Identity {
        let store = try queue(archive).read { try String.fetchOne($0, sql: Archive.identitySQL) }
        return Archive.Identity(owner: owner, store: try XCTUnwrap(store))
    }

    private struct Run {
        var pass: WhatsAppArchivePass
        var steps: [Archive.Request.Step] = []
        var deliveries: [[Archive.Record]] = []
    }

    private func run(_ progress: WhatsAppArchiveProgress, from mac: Archive, into phone: Archive, requests: Int = .max) throws -> Run {
        var result = Run(pass: WhatsAppArchivePass(resuming: progress))
        let local = try phone.identity()
        while result.steps.count < requests, let request = result.pass.next {
            let wire = try JSONEncoder().encode(request)
            let slice = try mac.slice(JSONDecoder().decode(Archive.Request.self, from: wire), source: desktop(mac))
            let reply = try JSONDecoder().decode(Archive.Slice.self, from: JSONEncoder().encode(slice))
            let records = try result.pass.adopt(reply, answering: request)
            if !records.isEmpty {
                try phone.merge(Archive.Page(source: reply.source, end: 0, more: false, records: records), into: local)
            }
            result.steps.append(request.step)
            result.deliveries.append(records)
        }
        return result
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
        XCTAssertEqual(first.pass.progress.tail, 80)
        XCTAssertEqual(first.pass.progress.store, "desktop")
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
        XCTAssertEqual(result.pass.progress.tail, 0)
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
        XCTAssertEqual(saved.walk, Archive.Position(time: 53, row: 53))
        let resumed = try run(saved, from: mac, into: phone)
        XCTAssertEqual(resumed.steps.first, .tail)
        XCTAssertFalse(resumed.steps.contains(.head))
        XCTAssertEqual(resumed.deliveries.joined().first?.id, "52")
        XCTAssertEqual(try held(phone), (1...100).map(String.init))
        XCTAssertTrue(resumed.pass.progress.caughtUp)
    }

    func testAChangedMacArchiveRestartsFromTheHeadWithoutDuplicates() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...100, to: mac, time: { $0 })
        let begun = try run(WhatsAppArchiveProgress(owner: owner), from: mac, into: phone, requests: 3)
        try queue(mac).write { try $0.execute(sql: "UPDATE retrieval_state SET store_id='rebuilt' WHERE id=1") }

        let after = try run(begun.pass.progress, from: mac, into: phone, requests: 2)
        XCTAssertEqual(after.steps, [.tail, .head])
        XCTAssertTrue(after.pass.restarted)
        XCTAssertEqual(after.deliveries[0].count, 0)
        XCTAssertEqual(after.pass.progress.store, "rebuilt")
        XCTAssertEqual(after.deliveries[1].first?.id, "100")

        let done = try finish(after.pass.progress, from: mac, into: phone)
        XCTAssertTrue(done.caughtUp)
        XCTAssertEqual(try held(phone), (1...100).map(String.init))
    }

    func testReceivingTheSamePageTwiceKeepsOneCopy() throws {
        let mac = try store("desktop")
        let phone = try store("phone", receiver: owner)
        try add(1...30, to: mac, time: { $0 })
        let request = Archive.Request(owner: owner, store: nil, step: .head, walk: nil, tail: nil)
        let slice = try mac.slice(request, source: desktop(mac))
        let page = Archive.Page(source: slice.source, end: 0, more: false, records: slice.records)
        let local = try phone.identity()
        try phone.merge(page, into: local)
        try phone.merge(page, into: local)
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
        XCTAssertEqual(caught.tail, 60)

        try add(61...62, to: mac, time: { 5_000 + $0 })
        try add(63...63, to: mac, time: { _ in 3 })
        let later = try run(caught, from: mac, into: phone)
        XCTAssertEqual(later.steps, [.tail])
        XCTAssertEqual(later.deliveries[0].map(\.id), ["61", "62", "63"])
        XCTAssertEqual(later.pass.progress.tail, 63)
        XCTAssertFalse(later.pass.more)
        XCTAssertEqual(try held(phone).count, 63)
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
            let head = try plan(Archive.headSQL)
            XCTAssertTrue(head.hasPrefix("SCAN m USING INDEX idx_messages_ts"), head)
            XCTAssertFalse(head.contains("TEMP B-TREE"), head)
            let walk = try plan(Archive.walkSQL, [10, 10])
            XCTAssertTrue(walk.hasPrefix("SEARCH m USING INDEX idx_messages_ts ((ts,rowid)<(?,?))"), walk)
            XCTAssertFalse(walk.contains("TEMP B-TREE"), walk)
            let scan = try plan(Archive.scan, [0])
            XCTAssertTrue(scan.contains("INTEGER PRIMARY KEY"), scan)
            XCTAssertFalse(scan.contains("TEMP B-TREE"), scan)
            let top = try plan(Archive.topSQL)
            XCTAssertFalse(top.contains("SCAN"), top)
            let any = try plan(Archive.anySQL)
            XCTAssertFalse(any.contains("TEMP B-TREE"), any)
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
        progress.store = "desktop"
        progress.tail = 9
        progress.walk = .init(time: 4, row: 2)
        progress.delivered = 7
        let file = WhatsAppArchiveProgress.file(in: root)
        try progress.save(file)
        XCTAssertEqual(WhatsAppArchiveProgress.load(file), progress)
        XCTAssertTrue(progress.started)
        XCTAssertFalse(progress.caughtUp)
    }
}
