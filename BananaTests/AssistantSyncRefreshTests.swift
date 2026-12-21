import SQLite3
import XCTest

final class AssistantSyncRefreshTests: XCTestCase {
    private var directory: URL!
    private var database: URL { directory.appendingPathComponent("agent.sqlite") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("AssistantSyncRefreshTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAMissingDatabaseHasNoStamp() {
        XCTAssertNil(AssistantDatabaseStamp.read(database: database))
    }

    func testReadingTheDatabaseLeavesItsStampAlone() throws {
        try session("CREATE TABLE conversations(id TEXT PRIMARY KEY, body TEXT); INSERT INTO conversations VALUES ('a', 'hello');")
        let exported = try XCTUnwrap(AssistantDatabaseStamp.read(database: database))

        try session("SELECT count(*) FROM conversations;")

        XCTAssertEqual(AssistantDatabaseStamp.read(database: database), exported)
    }

    func testWritingTheDatabaseChangesItsStamp() throws {
        try session("CREATE TABLE conversations(id TEXT PRIMARY KEY, body TEXT); INSERT INTO conversations VALUES ('a', 'hello');")
        let exported = try XCTUnwrap(AssistantDatabaseStamp.read(database: database))

        try session("INSERT INTO conversations VALUES ('b', 'again');")

        XCTAssertNotEqual(AssistantDatabaseStamp.read(database: database), exported)
    }

    func testAWriteStillInTheJournalChangesTheStamp() throws {
        try session("CREATE TABLE conversations(id TEXT PRIMARY KEY, body TEXT);")
        let exported = try XCTUnwrap(AssistantDatabaseStamp.read(database: database))
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "PRAGMA journal_mode=WAL; INSERT INTO conversations VALUES ('a', 'open');", nil, nil, nil), SQLITE_OK)

        XCTAssertNotEqual(AssistantDatabaseStamp.read(database: database), exported)
    }

    func testAStampSurvivesSavingAndLoading() throws {
        try session("CREATE TABLE conversations(id TEXT PRIMARY KEY);")
        let stamp = try XCTUnwrap(AssistantDatabaseStamp.read(database: database))
        let url = directory.appendingPathComponent("source.json")

        try stamp.save(to: url)

        XCTAssertEqual(AssistantDatabaseStamp.load(from: url), stamp)
    }

    func testTheRuntimeStartsOnlyWhenTheMirrorCouldBeBehind() throws {
        try session("CREATE TABLE conversations(id TEXT PRIMARY KEY);")
        let current = try XCTUnwrap(AssistantDatabaseStamp.read(database: database))
        var older = current
        older.files[0].size += 1

        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: false, database: current, exported: current), .skip)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: false, database: nil, exported: nil), .skip)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: false, database: current, exported: older), .export)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: false, database: current, exported: nil), .export)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: true, database: current, exported: current), .export)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: false, pendingCloudChanges: true, database: nil, exported: nil), .export)
        XCTAssertEqual(AssistantSyncRefresh.decide(liveHost: true, pendingCloudChanges: false, database: current, exported: current), .export)
    }

    func testInactivePeerSyncCreatesOneTemporaryHostAcrossExportTransferAndImport() async throws {
        actor Tracker {
            var created: [Int] = []
            var activated: [Int] = []
            var deactivated: [Int] = []
            var stopped: [Int] = []
            var usedForExport: [Int] = []
            var usedForImport: [Int] = []

            func make() -> Int {
                let id = created.count + 1
                created.append(id)
                return id
            }
            func markActivated(_ id: Int) { activated.append(id) }
            func markDeactivated(_ id: Int) { deactivated.append(id) }
            func markStopped(_ id: Int) { stopped.append(id) }
            func markExport(_ id: Int) { usedForExport.append(id) }
            func markImport(_ id: Int) { usedForImport.append(id) }
        }

        let tracker = Tracker()
        try await AssistantPeerSyncPass.run(
            withHost: { work in
                try await AssistantTemporaryHostLease.run(
                    liveHost: { nil },
                    makeHost: { await tracker.make() },
                    activate: { id in await tracker.markActivated(id) },
                    deactivate: { id in await tracker.markDeactivated(id) },
                    stop: { id in await tracker.markStopped(id) },
                    work: work
                )
            },
            export: { hostID in
                await tracker.markExport(hostID)
                return ["local-1"]
            },
            exchange: { _ in
                ["peer-1"]
            },
            importPeer: { hostID, _ in
                await tracker.markImport(hostID)
            }
        )

        let created = await tracker.created
        let activated = await tracker.activated
        let deactivated = await tracker.deactivated
        let stopped = await tracker.stopped
        let usedForExport = await tracker.usedForExport
        let usedForImport = await tracker.usedForImport
        XCTAssertEqual(created, [1])
        XCTAssertEqual(activated, [1])
        XCTAssertEqual(usedForExport, [1])
        XCTAssertEqual(usedForImport, [1])
        XCTAssertEqual(deactivated, [1])
        XCTAssertEqual(stopped, [1])
    }

    func testTemporaryHostLeaseTearsDownOnErrorAndCancellation() async {
        actor Tracker {
            var created = 0
            var deactivated = 0
            var stopped = 0

            func make() -> Int { created += 1; return created }
            func markDeactivated() { deactivated += 1 }
            func markStopped() { stopped += 1 }
        }
        struct SyncError: Error {}

        let errorTracker = Tracker()
        do {
            try await AssistantPeerSyncPass.run(
                withHost: { work in
                    try await AssistantTemporaryHostLease.run(
                        liveHost: { nil },
                        makeHost: { await errorTracker.make() },
                        activate: { _ in },
                        deactivate: { _ in await errorTracker.markDeactivated() },
                        stop: { _ in await errorTracker.markStopped() },
                        work: work
                    )
                },
                export: { _ in ["local-1"] },
                exchange: { _ -> [String] in throw SyncError() },
                importPeer: { _, _ in XCTFail("Should not import after transfer failure") }
            )
            XCTFail("Expected SyncError")
        } catch is SyncError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let errorCreated = await errorTracker.created
        let errorDeactivated = await errorTracker.deactivated
        let errorStopped = await errorTracker.stopped
        XCTAssertEqual(errorCreated, 1)
        XCTAssertEqual(errorDeactivated, 1)
        XCTAssertEqual(errorStopped, 1)

        let cancelTracker = Tracker()
        let task = Task {
            try await AssistantPeerSyncPass.run(
                withHost: { work in
                    try await AssistantTemporaryHostLease.run(
                        liveHost: { nil },
                        makeHost: { await cancelTracker.make() },
                        activate: { _ in },
                        deactivate: { _ in await cancelTracker.markDeactivated() },
                        stop: { _ in await cancelTracker.markStopped() },
                        work: work
                    )
                },
                export: { _ in ["local-1"] },
                exchange: { _ in
                    try await Task.sleep(for: .seconds(5))
                    return ["peer-1"]
                },
                importPeer: { _, _ in }
            )
        }
        try? await Task.sleep(for: .milliseconds(25))
        task.cancel()
        _ = await task.result

        let cancelCreated = await cancelTracker.created
        let cancelDeactivated = await cancelTracker.deactivated
        let cancelStopped = await cancelTracker.stopped
        XCTAssertEqual(cancelCreated, 1)
        XCTAssertEqual(cancelDeactivated, 1)
        XCTAssertEqual(cancelStopped, 1)
    }

    func testActiveLiveHostIsReusedWithoutCreatingOrStoppingTemporaryHost() async throws {
        actor Tracker {
            var created = 0
            var stopped = 0
            var usedIDs: [Int] = []

            func make() -> Int { created += 1; return created }
            func markStopped() { stopped += 1 }
            func record(_ id: Int) { usedIDs.append(id) }
        }

        let tracker = Tracker()
        try await AssistantPeerSyncPass.run(
            withHost: { work in
                try await AssistantTemporaryHostLease.run(
                    liveHost: { 99 },
                    makeHost: { await tracker.make() },
                    activate: { _ in XCTFail("Live host should not be re-activated") },
                    deactivate: { _ in XCTFail("Live host should not be deactivated") },
                    stop: { _ in await tracker.markStopped() },
                    work: work
                )
            },
            export: { hostID in
                await tracker.record(hostID)
                return ["local-1"]
            },
            exchange: { _ in ["peer-1"] },
            importPeer: { hostID, _ in
                await tracker.record(hostID)
            }
        )

        let created = await tracker.created
        let stopped = await tracker.stopped
        let usedIDs = await tracker.usedIDs
        XCTAssertEqual(created, 0)
        XCTAssertEqual(stopped, 0)
        XCTAssertEqual(usedIDs, [99, 99])
    }

    private func session(_ sql: String) throws {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(handle) }
        guard opened == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        let status = sqlite3_exec(handle, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000; " + sql, nil, nil, nil)
        XCTAssertEqual(status, SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
    }
}
