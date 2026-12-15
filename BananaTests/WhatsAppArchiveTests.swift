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

    private func run(_ progress: WhatsAppArchiveProgress, from mac: Archive, into phone: Archive, requests: Int = .max) throws -> Run {
        var result = Run(pass: WhatsAppArchivePass(resuming: progress))
        let local = try phone.identity()
        while result.steps.count < requests, let request = result.pass.next {
            let wire = try JSONEncoder().encode(request)
            let slice = try mac.slice(JSONDecoder().decode(Archive.Request.self, from: wire), source: desktop(mac))
            let reply = try JSONDecoder().decode(Archive.Slice.self, from: JSONEncoder().encode(slice))
            let change = try result.pass.adopt(reply, answering: request)
            try phone.receive(change.records, removing: change.removed, from: reply.source, into: local)
            result.steps.append(request.step)
            result.deliveries.append(change.records)
            result.removals.append(change.removed)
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
        XCTAssertEqual(local.pause(more: true), 1)
        XCTAssertEqual(local.pause(more: false), 60)
        let away = WhatsAppArchivePace(local: false)
        XCTAssertEqual(away, .gentle)
        XCTAssertEqual(away.requests, 1)
        XCTAssertEqual(away.pause(more: true), 5)
        XCTAssertEqual(away.pause(more: false), 60)
        XCTAssertEqual(WhatsAppArchivePass(resuming: WhatsAppArchiveProgress(owner: owner)).next?.step, .head)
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
            let changes = try plan(Archive.changesSQL, [0])
            XCTAssertTrue(changes.hasPrefix("SEARCH g USING INTEGER PRIMARY KEY (rowid>?)"), changes)
            XCTAssertTrue(changes.contains("SEARCH m USING INDEX sqlite_autoindex_messages_1 (chat_jid=? AND msg_id=?)"), changes)
            XCTAssertFalse(changes.contains("TEMP B-TREE"), changes)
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
