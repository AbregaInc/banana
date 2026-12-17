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

    private func session(_ sql: String) throws {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(handle) }
        guard opened == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        let status = sqlite3_exec(handle, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000; " + sql, nil, nil, nil)
        XCTAssertEqual(status, SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
    }
}
