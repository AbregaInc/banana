import XCTest
import GRDB

final class MailIndexSchemaTests: XCTestCase {
    private func database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        var migrations = DatabaseMigrator()
        MailIndexSchema.register(in: &migrations)
        try migrations.migrate(queue)
        return queue
    }

    func testRepeatedMigrationPreservesRowsAndUnsignedHistoryID() throws {
        let queue = try database()
        try queue.write { db in
            try db.execute(sql: "INSERT INTO account(email, checkpoint, limit_edge) VALUES (?, ?, ?)",
                           arguments: ["a@example.com", "18446744073709551615", 100])
        }
        var migrations = DatabaseMigrator()
        MailIndexSchema.register(in: &migrations)
        try migrations.migrate(queue)
        try queue.read { db in
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT checkpoint FROM account"), "18446744073709551615")
            XCTAssertEqual(try Int64.fetchOne(db, sql: "SELECT limit_edge FROM account"), 100)
        }
    }

    func testProviderIDsAreUniqueWithinAccountAndIndependentAcrossAccounts() throws {
        let queue = try database()
        try queue.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk,email) VALUES (1,'a@example.com'),(2,'b@example.com')")
            try db.execute(sql: "INSERT INTO thread(account_pk,gmail_id,tie) VALUES (1,'same',1),(2,'same',2)")
            XCTAssertThrowsError(try db.execute(sql: "INSERT INTO thread(account_pk,gmail_id,tie) VALUES (1,'same',3)"))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM thread"), 2)
        }
    }

    func testAttentionAndRecipientSummariesHaveIndependentStorage() throws {
        let queue = try database()
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO thread(account_pk,gmail_id,tie,people,people_total,recipients,recipients_total,attended_at)
                VALUES (1,'t',1,'[]',0,'[]',7,123)
                """)
            try db.execute(sql: "UPDATE thread SET last_date=456,subject='New subject'")
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM thread"))
            XCTAssertEqual(row["attended_at"] as Int64, 123)
            XCTAssertEqual(row["recipients_total"] as Int, 7)
        }
    }

    func testDatedAndUnreadPagesUseMembershipIndexesWithoutSorting() throws {
        let queue = try database()
        try queue.read { db in
            for unread in [false, true] {
                let sql = """
                    EXPLAIN QUERY PLAN
                    SELECT t.thread_pk, v.sort_key, v.tie FROM view_thread v
                    JOIN thread t ON t.thread_pk=v.thread_pk
                    WHERE v.view_pk=1 AND v.sort_key>0
                    \(unread ? "AND v.unread=1" : "")
                    AND (v.sort_key,v.tie)<(1000,1000)
                    ORDER BY v.sort_key DESC,v.tie DESC LIMIT 100
                    """
                let details = try Row.fetchAll(db, sql: sql).map { $0["detail"] as String }.joined(separator: "\n")
                XCTAssertFalse(details.contains("TEMP B-TREE"), details)
                XCTAssertFalse(details.contains("SCAN v"), details)
                XCTAssertTrue(details.contains("SEARCH v"), details)
            }
        }
    }

    func testConversationNotificationReadingQueryUsesIndexesWithoutSorting() throws {
        let queue = try DatabaseQueue()
        var migrations = DatabaseMigrator()
        MailIndexSchema.register(in: &migrations)
        MailActionIndex.register(in: &migrations)
        try migrations.migrate(queue)
        try queue.read { db in
            let details = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + MailLiveSource.latestConversationReadingSQL,
                                           arguments: ["a@example.com", "thread-1"])
                .map { $0["detail"] as String }
                .joined(separator: "\n")
            XCTAssertFalse(details.contains("TEMP B-TREE"), details)
            XCTAssertFalse(details.contains("SCAN "), details)
            XCTAssertTrue(details.contains("SEARCH a "), details)
            XCTAssertTrue(details.contains("SEARCH t "), details)
            XCTAssertTrue(details.contains("SEARCH m USING INDEX message_by_thread"), details)
        }
    }

    func testOvernightCandidateQueryReadsOneThreadThroughIndexes() throws {
        let queue = try DatabaseQueue()
        var migrations = DatabaseMigrator()
        MailIndexSchema.register(in: &migrations)
        MailActionIndex.register(in: &migrations)
        try migrations.migrate(queue)
        try queue.read { db in
            let details = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + MailOvernightDrafts.latestInboundSQL,
                                           arguments: ["a@example.com", "thread-1", 0, 0, 0, nil, nil])
                .map { $0["detail"] as String }
                .joined(separator: "\n")
            XCTAssertFalse(details.contains("SCAN a"), details)
            XCTAssertFalse(details.contains("SCAN t"), details)
            XCTAssertFalse(details.contains("SCAN m"), details)
            XCTAssertTrue(details.contains("USING INDEX message_by_thread"), details)
        }
    }
}
