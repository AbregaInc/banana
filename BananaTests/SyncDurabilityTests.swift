import Combine
import CryptoKit
import GRDB
import XCTest

@MainActor
private final class PendingActionSource: MessagingRelaySyncSource {
    var actions: [String: MessagingRelayAction] = [:]

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { [:] }
    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { [:] }
    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] {
        Dictionary(uniqueKeysWithValues: actions.values.filter { $0.status == .pending }
            .map { (MessagingSyncAdapter.actionRecordID($0.id), $0) })
    }
    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] { [:] }
    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] { [:] }
    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] { [:] }
    func removeSyncedMessagingRecords(type: String, ids: [String]) {}
    func noteMissingMessagingSyncKey() {}
}

@MainActor
final class SyncDurabilityTests: XCTestCase {
    private var catalog: DataCatalog!
    private var server: MemorySyncServer!
    private var logs: SpaceSyncTests.LogBox!
    private var folder: URL!
    private let extra = "plan.extra"

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DataCatalog", withExtension: "json"))
        catalog = try DataCatalog.decode(Data(contentsOf: url))
        server = MemorySyncServer(catalog: catalog)
        server.hubDevices = ["phone"]
        logs = SpaceSyncTests.LogBox()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sync-durability-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        MoveOver.current?.stop()
    }

    override func tearDown() async throws {
        MoveOver.journal = { LocalEditJournal.forBoundAccount() }
        MoveOver.current?.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func engine(_ store: TestStore, journal: LocalEditJournal?, mirror: RecordMirror? = nil,
                        device: String = "phone") async throws -> SpaceSync {
        var config = SpaceSync.Configuration(device: device, isHub: device == "phone", catalog: catalog)
        config.debounce = .seconds(3_600)
        let logs = self.logs!
        config.log = { logs.add("\(device): \($0)") }
        let engine = try SpaceSync(mirror: mirror ?? RecordMirror(), transport: MemoryTransport(server: server, device: device),
                                   config: config, journal: journal)
        await engine.registerAdapter(store)
        store.engine = engine
        return engine
    }

    private func item(_ title: String) -> [String: JSONValue] { ["title": .string(title)] }

    func testAnEditNotedThenTheProcessEndsBeforeTheDebounceGoesUpAtTheNextStart() async throws {
        let journalFile = folder.appendingPathComponent("acc.edits.sqlite")
        let mirrorFile = folder.appendingPathComponent("acc.sqlite")
        let store = TestStore(types: [extra])
        let first = try await engine(store, journal: LocalEditJournal(url: journalFile), mirror: RecordMirror(url: mirrorFile))
        await first.seed(types: [extra])
        store.set(extra, "a", item("Oats"))
        XCTAssertEqual(first.journal?.count, 1, "kept on disk the moment the store reported it")
        await first.stop()
        first.journal?.close()
        try first.mirror.close()
        XCTAssertNil(server.record(extra, "a"), "the process ended inside the debounce")

        let relaunched = TestStore(types: [extra])
        relaunched.items = store.items
        let reopened = try LocalEditJournal(url: journalFile)
        XCTAssertEqual(reopened.entries()[extra]?["a"]?.intent, .changed)
        let second = try await engine(relaunched, journal: reopened, mirror: RecordMirror(url: mirrorFile))
        await second.syncNow(reason: "start")
        XCTAssertEqual(server.visible(type: extra)["a"], item("Oats"))
        XCTAssertEqual(reopened.count, 0)
        await second.stop()
    }

    func testAKeptEditIsNotOverwrittenByAChangeThatArrivesBeforeTheStoresJoin() async throws {
        let store = TestStore(types: [extra])
        let journal = try LocalEditJournal()
        let phone = try await engine(store, journal: journal)
        await phone.seed(types: [extra])
        store.set(extra, "a", item("Draft"))
        await phone.syncNow(reason: "test")
        XCTAssertEqual(server.visible(type: extra)["a"], item("Draft"))
        server.inject(extra, "a", set: item("From the Mac"), clock: HLC(ms: HLCClock.ms(Date()) + 1, device: "mac").text)
        XCTAssertEqual(server.visible(type: extra)["a"], item("From the Mac"))
        store.set(extra, "a", item("Edited here"))
        await phone.stop()

        let relaunched = TestStore(types: [extra])
        relaunched.items = store.items
        var config = SpaceSync.Configuration(device: "phone", isHub: true, catalog: catalog)
        config.debounce = .seconds(3_600)
        let again = try SpaceSync(mirror: phone.mirror, transport: MemoryTransport(server: server, device: "phone"),
                                  config: config, journal: journal)
        await again.syncNow(reason: "start")
        await again.registerAdapter(relaunched)
        relaunched.engine = again
        XCTAssertEqual(relaunched.items[extra]?["a"], item("Edited here"), "the change that came first waits for the kept edit")
        await again.syncNow(reason: "kept edits")
        XCTAssertEqual(server.visible(type: extra)["a"], item("Edited here"))
        XCTAssertEqual(relaunched.items[extra]?["a"], item("Edited here"))
        XCTAssertEqual(journal.count, 0)
        await again.stop()
    }

    func testEditsNotedWhileNoMoveIsRunningAreKeptAndSent() async throws {
        let journal = try LocalEditJournal()
        MoveOver.journal = { journal }
        let store = TestStore(types: [extra])
        store.viaMoveOver = true
        store.items[extra] = ["gone": item("Old")]
        let seeding = try await engine(store, journal: journal)
        await seeding.seed(types: [extra])
        await seeding.stop()
        XCTAssertNotNil(server.visible(type: extra)["gone"])

        XCTAssertNil(MoveOver.current)
        store.set(extra, "workout", item("Run from the watch"))
        store.delete(extra, "gone")
        XCTAssertEqual(journal.entries()[extra]?["workout"]?.intent, .changed)
        XCTAssertEqual(journal.entries()[extra]?["gone"]?.intent, .deleted)

        let attached = try await engine(store, journal: journal, mirror: seeding.mirror)
        await attached.syncNow(reason: "stores attached")
        XCTAssertEqual(server.visible(type: extra)["workout"], item("Run from the watch"))
        XCTAssertNil(server.visible(type: extra)["gone"])
        XCTAssertNotNil(server.record(extra, "gone")?.deleted)
        XCTAssertEqual(journal.count, 0)
        await attached.stop()
    }

    func testAKeptEditClearsOnlyOnceTheOutboxHoldsItsFields() async throws {
        let journal = try LocalEditJournal()
        let store = TestStore(types: [extra])
        let phone = try await engine(store, journal: journal)
        server.offline = ["phone"]
        store.set(extra, "a", item("Oats"))
        await phone.syncNow(reason: "not seeded yet")
        XCTAssertEqual(journal.count, 1, "the type isn't seeded: nothing reached the outbox")
        let none = await phone.status().pendingRecords
        XCTAssertEqual(none, 0)

        await phone.seed(types: [extra])
        let held = try phone.mirror.read { try $0.pending(RecordKey(type: self.extra, id: "a")) }
        XCTAssertEqual(held?.fields["title"]?.value, .string("Oats"), "offline: the fields wait in the outbox")
        XCTAssertEqual(journal.count, 0, "and only then the kept note goes")

        server.offline = []
        await phone.syncNow(reason: "back")
        XCTAssertEqual(server.visible(type: extra)["a"], item("Oats"))

        server.offline = ["phone"]
        store.set(extra, "a", item("Porridge"))
        XCTAssertEqual(journal.count, 1)
        await phone.syncNow(reason: "offline edit")
        let edited = try phone.mirror.read { try $0.pending(RecordKey(type: self.extra, id: "a")) }
        XCTAssertEqual(edited?.fields["title"]?.value, .string("Porridge"))
        XCTAssertEqual(journal.count, 0)
        XCTAssertEqual(server.visible(type: extra)["a"], item("Oats"))
        await phone.stop()
    }

    func testANoteMadeAfterACollectionStaysUntilItsOwnCollection() throws {
        let journal = try LocalEditJournal()
        let first = try XCTUnwrap(journal.note(extra, ["a"], .changed))
        let second = try XCTUnwrap(journal.note(extra, ["a"], .offered))
        XCTAssertGreaterThan(second, first)
        XCTAssertEqual(journal.entries()[extra]?["a"], LocalIntents.Entry(intent: .changed, gen: second),
                       "an offer never weakens an edit")
        journal.resolve(extra, ["a": first])
        XCTAssertEqual(journal.count, 1, "the later note wasn't collected yet")
        journal.resolve(extra, ["a": second])
        XCTAssertEqual(journal.count, 0)

        let memory = LocalIntents.Entry(intent: .offered, gen: 9)
        let kept = LocalIntents.Entry(intent: .deleted, gen: 7)
        XCTAssertEqual(LocalIntents.combine(memory, kept), LocalIntents.Entry(intent: .deleted, gen: 9))
        XCTAssertEqual(LocalIntents.combine(LocalIntents.Entry(intent: .changed, gen: 9), kept).intent, .changed)
    }

    func testJournalQueriesReadByKey() throws {
        let journal = try LocalEditJournal()
        journal.note(extra, ["a", "b"], .changed)
        let byType = try journal.queryPlan(LocalEditJournal.idsSQL, [extra])
        XCTAssertTrue(byType.contains("SEARCH edit USING PRIMARY KEY (type=?)"), byType)
        let resolve = try journal.queryPlan(LocalEditJournal.resolveSQL, [extra, "a", 1])
        XCTAssertTrue(resolve.contains("SEARCH edit USING PRIMARY KEY (type=? AND id=?)"), resolve)
        let all = try journal.queryPlan(LocalEditJournal.entriesSQL, [])
        XCTAssertTrue(all.contains("SCAN edit"), all)
        XCTAssertFalse(all.contains("TEMP B-TREE"), all)
        let note = try journal.queryPlan(LocalEditJournal.noteSQL, [extra, "a", "changed", 3])
        XCTAssertFalse(note.contains("SCAN"), note)
    }

    func testNotesLeaveTheCheckpointToTheEngine() throws {
        let file = folder.appendingPathComponent("wal.edits.sqlite")
        let journal = try LocalEditJournal(url: file)
        func walBytes() -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: file.path + "-wal"))?[.size] as? NSNumber)?.intValue ?? -1
        }
        var gens: [String: Int64] = [:]
        for n in 0..<1_500 { gens["e\(n)"] = journal.note(extra, ["e\(n)"], .changed) }
        XCTAssertEqual(gens.count, 1_500)
        XCTAssertGreaterThan(walBytes(), 1_200 * (4_096 + 24), "no checkpoint ran on the thread that noted")
        journal.resolve(extra, gens)
        XCTAssertEqual(journal.count, 0)
        XCTAssertEqual(walBytes(), 0, "resolving, on the engine, checkpoints")
        journal.close()
    }

    func testTheJournalLivesBesideTheMirrorAndOutOfBackups() throws {
        let url = LocalEditJournal.url(account: "acc/1", in: folder)
        XCTAssertEqual(url.lastPathComponent, "acc_1.edits.sqlite")
        XCTAssertEqual(url.deletingLastPathComponent(), RecordMirror.url(account: "acc/1", in: folder).deletingLastPathComponent())
        let journal = try XCTUnwrap(LocalEditJournal.shared(account: "acc/1", in: folder))
        XCTAssertTrue(journal === LocalEditJournal.shared(account: "acc/1", in: folder))
        journal.note(extra, ["a"], .changed)
        let excluded = try url.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)
        LocalEditJournal.discard(account: "acc/1", in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(LocalEditJournal.shared(account: "acc/1", in: folder)?.count, 0)
        LocalEditJournal.discard(account: "acc/1", in: folder)
    }

    func testTheNetworkComingBackRunsAPass() async throws {
        let store = TestStore(types: [extra])
        let phone = try await engine(store, journal: try LocalEditJournal())
        await phone.seed(types: [extra])
        server.offline = ["phone"]
        store.set(extra, "a", item("Oats"))
        await phone.syncNow(reason: "offline")
        XCTAssertNil(server.record(extra, "a"))

        let online = CurrentValueSubject<Bool, Never>(true)
        var runs = 0
        var passes: [Task<Void, Never>] = []
        let trigger = SyncTriggers.whenNetworkReturns(online) {
            runs += 1
            passes.append(Task { await phone.syncNow(reason: "network back") })
        }
        online.send(true)
        XCTAssertEqual(runs, 0, "already online: nothing to do")
        online.send(false)
        server.offline = []
        online.send(true)
        XCTAssertEqual(runs, 1)
        for pass in passes { await pass.value }
        XCTAssertEqual(server.visible(type: extra)["a"], item("Oats"))
        XCTAssertTrue(logs.all.contains { $0.contains("network back") && $0.contains("sent 1 record") }, logs.all.joined(separator: "\n"))
        trigger.cancel()
        await phone.stop()
    }

    func testAFailedPassNamesTheKindsShortIdsAndStatus() async throws {
        let store = TestStore(types: [extra, "plan.override"])
        let phone = try await engine(store, journal: nil)
        await phone.seed(types: [extra, "plan.override"])
        server.offline = ["phone"]
        store.set(extra, "3f2a91c0-0000-4000-8000-000000000001", item("A"))
        store.set(extra, "77ab12de-0000-4000-8000-000000000002", item("B"))
        store.set("plan.override", "o1", item("O"))
        await phone.syncNow(reason: "change")
        let line = try XCTUnwrap(logs.all.first { $0.contains("sync failed") })
        XCTAssertTrue(line.contains("plan.extra ×2 (3f2a91c0, 77ab12de)"), line)
        XCTAssertTrue(line.contains("plan.override ×1 (o1)"), line)
        XCTAssertTrue(line.contains("3 record(s) wait"), line)

        let status = SpaceSync.failureLine(reason: "tick", changes: [], error: SyncTransportError.status(503, "unavailable"))
        XCTAssertEqual(status, "tick: sync failed (HTTP 503 unavailable); nothing was waiting to go up")
        let changes = (0..<7).map { SyncRequest.Change(type: extra, id: "id-\($0)-long-tail", set: [:], clocks: [:]) }
        XCTAssertEqual(SpaceSync.failureLine(reason: "x", changes: changes, error: URLError(.notConnectedToInternet)),
                       "x: sync failed (network error -1009); 7 record(s) wait: plan.extra ×7 (id-0-lon, id-1-lon, id-2-lon, id-3-lon, id-4-lon +2)")
        await phone.stop()
    }

    func testPendingRelayActionsAreNotedAtLoadAndReachTheService() async throws {
        let journal = try LocalEditJournal()
        MoveOver.journal = { journal }
        func action(_ id: String, _ status: MessagingRelayAction.Status) -> MessagingRelayAction {
            MessagingRelayAction(id: id, ownerJID: "15550100001@s.whatsapp.net", kind: .send, chatJID: "15550100002@s.whatsapp.net",
                                 text: "See you at 7", createdAtMS: 1_760_100_005_000, updatedAtMS: 1_760_100_005_000, status: status)
        }
        let loaded = ["q": action("q", .pending), "d": action("d", .done), "f": action("f", .failed)]
        XCTAssertEqual(MessagingSyncAdapter.pendingActionRecordIDs(loaded.values), ["act:q"])

        XCTAssertNil(MoveOver.current)
        MessagingSyncAdapter.notePendingActions(loaded.values)
        XCTAssertEqual(journal.entries()[MessagingSyncAdapter.actionType].map { Set($0.keys) }, ["act:q"])

        let source = PendingActionSource()
        source.actions = loaded
        var config = SpaceSync.Configuration(device: "phone", isHub: true, catalog: catalog)
        config.debounce = .seconds(3_600)
        let phone = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "phone"),
                                  config: config, journal: journal)
        await phone.registerAdapter(MessagingSyncAdapter.adapter(source, crypto: MessagingSyncCrypto(key: SymmetricKey(size: .bits256))))
        await phone.seed(types: MessagingSyncAdapter.allTypes, waitsForHub: false)
        XCTAssertNotNil(server.record(MessagingSyncAdapter.actionType, "act:q"), "the queued send reached the service")
        XCTAssertNil(server.record(MessagingSyncAdapter.actionType, "act:d"))
        XCTAssertEqual(journal.count, 0)
        await phone.stop()
    }

    func testAnAnswerOf401GoesToTheAccountsSignInHandling() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SignedOutProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let heard = HeardRefusals()
        var transport = HTTPSyncTransport(host: "service.example", account: "acc-1", credentials: { ("session-1", "acc-1") })
        transport.urlSession = session
        transport.sessionRefused = { session, answer in heard.add(session, answer) }

        SignedOutProtocol.status = 401
        do {
            _ = try await transport.sync(SyncRequest(device: "d", since: 0, changes: []))
            XCTFail("a 401 is an error")
        } catch {
            XCTAssertEqual(error as? SyncTransportError, .status(401, "signed_out"))
        }
        XCTAssertEqual(heard.all.map(\.session), ["session-1"])
        XCTAssertEqual(heard.all.first.flatMap { BananaService.failure(in: $0.answer) }, "signed_out")

        SignedOutProtocol.status = 500
        _ = try? await transport.reportSyncState(device: "d", seededAt: nil, flippedAt: nil, seeded: nil)
        XCTAssertEqual(heard.all.count, 1, "only a 401 is the account's business")
        SignedOutProtocol.status = 401
        _ = try? await transport.reportSyncState(device: "d", seededAt: nil, flippedAt: nil, seeded: nil)
        XCTAssertEqual(heard.all.count, 2)
    }

    func testNotingAChangeCostsWellUnderAMillisecondOnTheMainThread() async throws {
        let store = TestStore(types: [extra])
        let baseline = try await engine(store, journal: nil)
        let without = measureNotes(baseline, prefix: "base")
        await baseline.stop()

        let journal = try LocalEditJournal(url: folder.appendingPathComponent("cost.edits.sqlite"))
        let kept = try await engine(TestStore(types: [extra]), journal: journal,
                                    mirror: RecordMirror(url: folder.appendingPathComponent("cost.sqlite")))
        let quiet = measureNotes(kept, prefix: "quiet")

        let mirror = kept.mirror
        let writing = DispatchSemaphore(value: 0)
        let busy = Task.detached(priority: .userInitiated) { () -> Int in
            var rounds = 0
            for round in 0..<200 {
                try? mirror.write { tx in
                    if round == 0 { writing.signal() }
                    for n in 0..<500 {
                        try tx.enqueue(RecordKey(type: "plan.extra", id: "bulk-\(round)-\(n)"), fields: ["title": .string("x")],
                                       clock: HLC(ms: 1_760_000_000_000 + Int64(n), device: "phone").text)
                    }
                }
                rounds += 1
            }
            return rounds
        }
        writing.wait()
        let loaded = measureNotes(kept, prefix: "busy")
        let mirrorWritesMeanwhile = await busy.value
        XCTAssertEqual(mirrorWritesMeanwhile, 200)

        let fresh = folder.appendingPathComponent("open.edits.sqlite")
        let openStarted = ContinuousClock.now
        let opened = try LocalEditJournal(url: fresh)
        let firstOpen = ContinuousClock.now - openStarted
        opened.close()
        let reopenStarted = ContinuousClock.now
        _ = try LocalEditJournal(url: fresh)
        let reopen = ContinuousClock.now - reopenStarted

        print("JOURNAL-COST without-journal \(without.line)")
        print("JOURNAL-COST with-journal \(quiet.line)")
        print("JOURNAL-COST with-journal-mirror-busy \(loaded.line)")
        print("JOURNAL-COST open-new \(firstOpen) open-existing \(reopen)")
        await kept.stop()
        let budget = CostBudget(self)
        budget.expect(quiet.p95 / 1_000, below: 1, quiet.line)
        budget.expect(loaded.p95 / 1_000, below: 1, loaded.line)
        try budget.finish()
    }

    private struct Timings {
        var inOrder: [Double]
        var samples: [Double] { inOrder.sorted() }
        func at(_ q: Double) -> Double { samples[min(samples.count - 1, Int(Double(samples.count) * q))] }
        var p50: Double { at(0.5) }
        var p95: Double { at(0.95) }
        var p99: Double { at(0.99) }
        var slowest: Int { inOrder.indices.max { inOrder[$0] < inOrder[$1] } ?? 0 }
        var line: String {
            String(format: "n=%d p50=%.1fus p95=%.1fus p99=%.1fus max=%.1fus at note #%d over-1ms=%d", inOrder.count, p50, p95, p99,
                   samples.last ?? 0, slowest, inOrder.filter { $0 > 1_000 }.count)
        }
    }

    private func measureNotes(_ engine: SpaceSync, prefix: String, count: Int = 1_000) -> Timings {
        var samples: [Double] = []
        samples.reserveCapacity(count)
        for n in 0..<count {
            let id = n % 4 == 0 ? "\(prefix)-same" : "\(prefix)-\(n)"
            let started = DispatchTime.now().uptimeNanoseconds
            engine.changed(type: extra, ids: [id])
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000)
        }
        return Timings(inOrder: samples)
    }
}

private final class HeardRefusals: @unchecked Sendable {
    private let lock = NSLock()
    private var heard: [(session: String, answer: Data)] = []
    func add(_ session: String, _ answer: Data) { lock.lock(); heard.append((session, answer)); lock.unlock() }
    var all: [(session: String, answer: Data)] { lock.lock(); defer { lock.unlock() }; return heard }
}

private final class SignedOutProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 401
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = Self.status
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((status == 401 ? #"{"error":"signed_out"}"# : #"{"error":"server"}"#).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
