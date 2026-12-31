import XCTest
import GRDB

final class MailLocalSearchTests: XCTestCase {
    private func makeReader(count: Int = 6001) async throws -> MailIndexReader {
        let root = FileManager.default.temporaryDirectory.appending(path: "mail-search-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk,email) VALUES (1,'a@example.com'),(2,'b@example.com')")
            try db.execute(sql: """
                WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<\(count))
                INSERT INTO thread(thread_pk,account_pk,gmail_id,tie,last_date,subject,people,recipients)
                SELECT x,1+x%2,'t'||x,x,10000+x,'Summary','[]','[]' FROM n;
                INSERT INTO message(msg_pk,account_pk,gmail_id,thread_pk,subject,snippet,from_addr,recipients)
                SELECT thread_pk,account_pk,'m'||thread_pk,thread_pk,'Café project '||thread_pk,'budget planning','sender@example.com',
                    '{"to":["recipient@example.com"],"cc":[],"bcc":[]}' FROM thread;
                """)
        }
        return MailIndexReader(stores: stores)
    }
    func testRankedReaderReconcilesRenamesAndReusedIDsAcrossRelaunch() async throws {
        let reader = try await makeReader(count: 4), stores = reader.stores
        var first: MailRankedIndex? = MailRankedIndex(stores)
        try await stores.blobs.write { db in
            try db.execute(sql: "INSERT INTO attachment(account,gmail_id,part_id,filename) VALUES ('a@example.com','m2','1','expense-report.pdf')")
        }
        try await first!.synchronize()
        let file = try await first!.top("expense-report.pdf", allowed:["A@EXAMPLE.COM"])
        XCTAssertEqual(file?.first?.threadPK, 2)
        let other = try await first!.top("expense-report.pdf", allowed:["b@example.com"])
        XCTAssertTrue(other?.isEmpty == true)
        try await stores.blobs.write { db in try db.execute(sql:"UPDATE attachment SET filename='itinerary.txt'") }
        let stale = try await first!.top("expense-report.pdf", allowed:["a@example.com"])
        XCTAssertNil(stale)
        first = nil
        let next = MailRankedIndex(stores)
        try await next.synchronize()
        let renamed = try await next.top("itinerary.txt", allowed:["a@example.com"])
        let old = try await next.top("expense", allowed:["a@example.com"])
        XCTAssertEqual(renamed?.first?.threadPK,2)
        XCTAssertTrue(old?.isEmpty == true)
        try await stores.index.write { db in
            try db.execute(sql:"DELETE FROM message WHERE msg_pk=2; INSERT INTO message(msg_pk,account_pk,gmail_id,thread_pk,subject) VALUES(2,1,'different',4,'Replacement')")
        }
        try await next.synchronize()
        let removed = try await next.top("itinerary",allowed:["a@example.com"])
        let replacement = try await next.top("replacement",allowed:["a@example.com"])
        XCTAssertTrue(removed?.isEmpty == true)
        XCTAssertEqual(replacement?.first?.threadPK,4)
    }

    func testAttachmentTextIsSearchableAndFollowsItsChanges() async throws {
        let stores = try await makeReader(count: 4).stores
        let index = MailRankedIndex(stores)
        try await index.synchronize()
        let before = try await index.top("hetzner invoice", allowed: ["a@example.com"])
        XCTAssertEqual(before?.count, 0)
        try await stores.blobs.write { db in
            try MailCloudText.store([("A@example.com", "m2", [MailCloudText.Part(partId: "1", name: "statement.pdf", text: "Hetzner invoice for November")])], in: db)
        }
        try await index.synchronize()
        let found = try await index.top("hetzner invoice", allowed: ["a@example.com"])
        XCTAssertEqual(found?.first?.threadPK, 2)
        XCTAssertEqual(found?.first?.snippet, "Hetzner invoice for November · statement.pdf",
                       "a row found by its file shows the file and its words")
        let bySubject = try await index.top("summary", allowed: ["a@example.com"])
        XCTAssertFalse(bySubject?.contains { $0.snippet.contains("statement.pdf") } ?? true, "a row its own text explains keeps its snippet")
        let otherAccount = try await index.top("hetzner", allowed: ["b@example.com"])
        XCTAssertEqual(otherAccount?.count, 0)
        try await stores.blobs.write { db in try db.execute(sql: "DELETE FROM attachment_text") }
        try await index.synchronize()
        let gone = try await index.top("hetzner", allowed: ["a@example.com"])
        XCTAssertEqual(gone?.count, 0)
    }

    func testAttachmentExcerptNamesTheFileAndCutsAroundTheFirstMatch() {
        let long = String(repeating: "terms and conditions ", count: 10) + "Monthly rent is 2,400 dollars, due on the first." + String(repeating: " filler", count: 40)
        let stored = MailCloudText.indexed([.init(partId: "1", name: "notes.txt", text: "grocery list"),
                                            .init(partId: "2", name: "Lease Final.pdf", text: long)])
        let excerpt = MailCloudText.excerpt(stored, words: ["rent"])
        XCTAssertTrue(excerpt?.hasPrefix("…Monthly rent is 2,400 dollars") == true, excerpt ?? "nil")
        XCTAssertTrue(excerpt?.hasSuffix("… · Lease Final.pdf") == true, excerpt ?? "nil")
        XCTAssertEqual(MailCloudText.excerpt(stored, words: ["grocery"]), "grocery list · notes.txt")
        XCTAssertNil(MailCloudText.excerpt(stored, words: ["passport"]))
    }

    func testOriginalMIMEFilenameSupersedesCachedPartMetadata() async throws {
        let stores = try await makeReader(count: 4).stores
        let index = MailRankedIndex(stores)
        try await stores.blobs.write { db in
            let structure = try MailBlobCodec.encode(Data(#"{"attachments":[{"partID":"1","name":"revised.ods","isInline":false},{"partID":"2","name":"hiddenlogo.png","isInline":true}]}"#.utf8))
            try db.execute(sql: """
                INSERT INTO content(account,gmail_id,thread_id,internal_date,fts_rowid,headers,structure,level,bytes,stored_at,opened_at)
                VALUES('a@example.com','m2','t2',1,1,x'',?,1,0,1,1)
                """, arguments: [structure])
            try db.execute(sql: """
                INSERT INTO attachment(account,gmail_id,part_id,filename) VALUES
                ('a@example.com','m2','1','original.xlsx'),('a@example.com','m2','2','hiddenlogo.png')
                """)
        }
        try await index.synchronize()
        let current = try await index.top("revised.ods", allowed: ["a@example.com"])
        let old = try await index.top("original", allowed: ["a@example.com"])
        let inline = try await index.top("hiddenlogo", allowed: ["a@example.com"])
        XCTAssertEqual(current?.first?.threadPK, 2)
        XCTAssertEqual(old?.count, 0)
        XCTAssertEqual(inline?.count, 0)
    }

    func testInterruptedBodyReplacementRetainsQueueAndRetriesAfterOpeningAgain() async throws {
        let stores = try await makeReader(count: 4).stores
        try await stores.index.write { try $0.execute(sql: "UPDATE message SET fts_state=2 WHERE msg_pk=2") }
        try await stores.blobs.write { db in
            let text = try MailBlobCodec.encode(Data("originalpassage".utf8))
            try db.execute(sql: """
                INSERT INTO prepared(account,gmail_id,prep_version,body,text,bytes,made_at)
                VALUES ('a@example.com','m2',1,?,?,10,1)
                """, arguments: [text,text])
        }
        var first: MailRankedIndex? = MailRankedIndex(stores)
        try await first!.synchronize()
        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE prepared SET text=?", arguments: [try MailBlobCodec.encode(Data("replacementpassage".utf8))])
        }
        try await stores.index.write { try $0.execute(sql: """
            CREATE TRIGGER fail_hint BEFORE INSERT ON ranked_hint BEGIN SELECT RAISE(ABORT,'fixture failure'); END
            """) }
        do {
            try await first!.synchronize()
            XCTFail("the failed acknowledgement must be retried")
        } catch {}
        let dirty = try await stores.blobs.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_blob_dirty") }
        XCTAssertEqual(dirty, 1)
        first = nil
        try await stores.index.write { try $0.execute(sql: "DROP TRIGGER fail_hint") }
        let reopened = MailRankedIndex(stores)
        try await reopened.synchronize()
        let new = try await reopened.top("replacementpassage", allowed: ["a@example.com"])
        let old = try await reopened.top("originalpassage", allowed: ["a@example.com"])
        XCTAssertEqual(new?.map(\.threadPK), [2])
        XCTAssertTrue(old?.isEmpty == true)
    }

    @MainActor func testRankedSnapshotPagesPastPromotedMatchesAndScopesActions() async throws {
        let reader = try await makeReader(count:220), stores = reader.stores
        let rank = MailRankedIndex(stores)
        try await rank.synchronize()
        let search = MailGmailSearch(stores:stores,ranked:rank,dependencies:.init(api:MailGmailSearchTests.Gmail(),
            token:{ _ in throw GmailError.networkDisabled },store:{ _,_ in },accounts:{ [] },changed:{}))
        let allowed: Set<String> = ["a@example.com"]
        var scope = MailScope(place:.search("budget"))
        func page(_ scope:MailScope, _ limit:Int) async throws -> MailListSnapshot {
            try await search.snapshot(scope,limit:limit,fresh:true,allowedAccounts:allowed,through:0) {
                MailRowMapper.row($0,labels:[],reason:nil,in:scope)
            }
        }
        let shell = try await page(scope,5)
        let mailbox = try await page(scope,105)
        XCTAssertEqual(shell.rows.map(\.id),Array(mailbox.rows.prefix(5)).map(\.id))
        XCTAssertEqual(mailbox.rows.prefix(100).last?.key.group,-1)
        XCTAssertEqual(mailbox.rows.last?.key.group,0)
        XCTAssertTrue(mailbox.rows.allSatisfy { $0.id.account == "a@example.com" })
        scope.before = shell.rows.last?.key
        let afterRank = try await page(scope,5)
        XCTAssertEqual(afterRank.rows.map(\.id),Array(mailbox.rows[5..<10]).map(\.id))
        scope.before = mailbox.rows.last?.key
        let last = try await page(scope,105)
        XCTAssertEqual(Set((mailbox.rows+last.rows).map(\.id)).count,110)
        XCTAssertEqual(last.rows.count,5)
        let query = try XCTUnwrap(search.actionQuery(scope,from:shell.rows.last?.key,allowed:allowed))
        let selected = try await reader.search(query)
        XCTAssertTrue(Set(selected.map(\.thread)).isDisjoint(with:shell.rows.prefix(4).map(\.id.thread)))
    }

    func testRetainedHistoryKeysetAndAccountIsolation() async throws {
        let reader = try await makeReader()
        var query = MailLocalSearchQuery(text: "CAFE proj", account: "A@EXAMPLE.COM", limit: 47)
        var ids: [Int64] = []
        repeat {
            let rows = try await reader.search(query)
            guard let last = rows.last else { break }
            ids += rows.map(\.threadPK)
            query.before = MailOrderKey(group: 0, sortKey: last.sortKey, tie: last.tie)
        } while true
        XCTAssertEqual(ids, stride(from: 6000, through: 2, by: -2).map(Int64.init))
        let sender = try await reader.search(MailLocalSearchQuery(text: "sender@example", account: nil))
        let recipient = try await reader.search(MailLocalSearchQuery(text: "recipient", account: nil))
        XCTAssertEqual(sender.count, 50); XCTAssertEqual(recipient.count, 50)
        let blank = try await reader.search(MailLocalSearchQuery(text: "\"* ()", account: nil))
        XCTAssertTrue(blank.isEmpty)
    }

    func testBodyPageReadsUntilAnotherConversationOrTheMessageCap() async throws {
        let reader = try await makeReader(count: 402)
        let stores = reader.stores
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET fts_state=2")
        }
        try await stores.searchWriter.write { db in
            try db.execute(sql: """
                WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<402)
                INSERT INTO body_doc(rowid,msg_pk) SELECT x,x FROM n;
                INSERT INTO msg_fts(rowid,body)
                SELECT rowid,CASE WHEN rowid<=399 THEN 'memo subset' ELSE 'memo' END FROM body_doc;
                """)
        }
        let all = MailLocalSearchQuery(text: "memo", account: nil, limit: 2)
        let first = try await stores.searchReader.read { try MailLocalSearch.bodyThreads(all, in: $0) }
        XCTAssertEqual(first.threads, [402, 401])
        XCTAssertTrue(first.more)

        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET thread_pk=2-msg_pk%2")
        }
        let capped = try await stores.searchReader.read { try MailLocalSearch.bodyThreads(all, in: $0) }
        XCTAssertEqual(capped.threads, [2, 1])
        XCTAssertTrue(capped.more)
        let subset = MailLocalSearchQuery(text: "subset", account: nil, limit: 2)
        let exhausted = try await stores.searchReader.read { try MailLocalSearch.bodyThreads(subset, in: $0) }
        XCTAssertEqual(exhausted.threads, [1, 2])
        XCTAssertFalse(exhausted.more)
    }

    func testEditsDeletesAndMultipleMessageHitsAreAtomic() async throws {
        let reader = try await makeReader()
        try await reader.stores.index.write { db in
            try db.execute(sql: "UPDATE message SET subject='unique needle' WHERE msg_pk=1")
            try db.execute(sql: "INSERT INTO message(msg_pk,account_pk,gmail_id,thread_pk,subject) VALUES (7000,2,'second',1,'unique needle')")
        }
        var rows = try await reader.search(MailLocalSearchQuery(text: "unique needle", account: nil))
        XCTAssertEqual(rows.map(\.threadPK), [1])
        try await reader.stores.index.write { db in
            try db.execute(sql: "DELETE FROM message WHERE msg_pk=7000")
            try db.execute(sql: "UPDATE message SET subject='replaced' WHERE msg_pk=1")
        }
        rows = try await reader.search(MailLocalSearchQuery(text: "unique needle", account: nil))
        XCTAssertTrue(rows.isEmpty)
    }
    func testLiveStructuredFiltersUseDiskRowsAndPreservePaging() async throws {
        let reader = try await makeReader(count: 120)
        try await reader.stores.index.write { db in
            try db.execute(sql: "UPDATE thread SET unread_count=1 WHERE thread_pk IN (2,4,6)")
            try db.execute(sql: "UPDATE message SET from_name='Alex Morgan',from_addr='alex@example.com' WHERE msg_pk IN (2,6)")
        }
        let unread = LiveFilter(scope: "mail", terms: [.init(field: "unread", op: "is", value: "true")])
        var query = MailLocalSearchQuery(text: unread.searchExpression, account: "a@example.com", limit: 2)
        let first = try await reader.search(query)
        XCTAssertEqual(first.map(\.threadPK), [6,4])
        query.before = MailOrderKey(group: 0, sortKey: first.last!.sortKey, tie: first.last!.tie)
        let second = try await reader.search(query)
        XCTAssertEqual(second.map(\.threadPK), [2])
        var sender = unread
        sender.terms.append(.init(field: "person", op: "contains", value: "Alex Morgan"))
        let sent = try await reader.search(MailLocalSearchQuery(text: sender.searchExpression, account: nil))
        XCTAssertEqual(sent.map(\.threadPK), [6,2])
        let wrongAccount = try await reader.search(MailLocalSearchQuery(text: sender.searchExpression, account: "b@example.com"))
        XCTAssertTrue(wrongAccount.isEmpty)
        let future = try await reader.search(MailLocalSearchQuery(text: "banana-filter:invalid", account: nil))
        XCTAssertTrue(future.isEmpty)
        let invalid = LiveFilter(scope: "mail", terms: [.init(field: "bogus", op: "is", value: "true")])
        let rejected = try await reader.search(MailLocalSearchQuery(text: invalid.searchExpression, account: nil))
        XCTAssertTrue(rejected.isEmpty)
    }

    func testNewestFirstAndMatchFirstPlansFindTheSameThreadsPageByPage() async throws {
        let reader = try await makeReader()
        try await reader.stores.index.write { db in
            try db.execute(sql: """
                INSERT INTO message(msg_pk,account_pk,gmail_id,thread_pk,subject,snippet,from_addr,recipients)
                SELECT 10000+thread_pk,account_pk,'extra'||thread_pk,thread_pk,'Budget follow-up','budget again','sender@example.com','{}'
                FROM thread WHERE thread_pk % 7 = 0
                """)
        }
        let starts = [
            MailLocalSearchQuery(text: "budget", account: nil),
            MailLocalSearchQuery(text: "CAFE proj", account: "A@EXAMPLE.COM", limit: 47),
            MailLocalSearchQuery(text: "follow", account: "b@example.com", limit: 13),
            MailLocalSearchQuery(text: "60", account: nil, filters: [.unread]),
            MailLocalSearchQuery(text: "60", account: nil),
        ]
        for start in starts {
            let pages = try await reader.stores.index.read { db in
                try [0, Int.max].map { threshold -> [Int64] in
                    var query = start, ids: [Int64] = []
                    while true {
                        let rows = try MailIndexReader.search(query, in: db, newestFirstFrom: threshold)
                        guard let last = rows.last else { return ids }
                        ids += rows.map(\.threadPK)
                        query.before = MailOrderKey(group: 0, sortKey: last.sortKey, tie: last.tie)
                    }
                }
            }
            XCTAssertEqual(pages[0], pages[1], start.text)
            XCTAssertEqual(Set(pages[0]).count, pages[0].count, start.text)
            if start.filters.isEmpty { XCTAssertFalse(pages[0].isEmpty, start.text) }
        }
    }

    func testSearchChipsUseTheSameIndexedFlagsForLocalAndReconciledThreads() async throws {
        let stores = try await makeReader(count: 8).stores
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE thread SET flags = (thread_pk % 4) * ?, unread_count = (thread_pk > 4)",
                           arguments: [MailThreadFlags.hasAttachment.rawValue])
        }
        let inputs: [(Set<MailFilter>, [Int64])] = [
            ([.files], [1, 3, 5, 7]), ([.invites], [2, 3, 6, 7]),
            ([.files, .invites], [3, 7]), ([.unread, .invites, .files], [7])
        ]
        for (filters, expected) in inputs {
            try await stores.index.read { db in
                let query = MailLocalSearchQuery(text: "budget", account: nil, filters: filters)
                let listed = (1...8).map { (account: $0.isMultiple(of: 2) ? "a@example.com" : "b@example.com", thread: "t\($0)") }
                let merged = try MailIndexReader.threads(listed, filters: filters, before: nil, allowedAccounts: nil, in: db)
                XCTAssertEqual(merged.map(\.threadPK).sorted(), expected)
                for threshold in [1, 100] {
                    let hits = try MailIndexReader.search(query, in: db, newestFirstFrom: threshold)
                    XCTAssertEqual(hits.map(\.threadPK).sorted(), expected)
                    let statement = try XCTUnwrap(MailIndexReader.searchStatement(query, in: db, newestFirstFrom: threshold))
                    let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
                        .map { $0["detail"] as String }.joined(separator: "\n")
                    XCTAssertTrue(plan.contains("SCAN mail_header_search VIRTUAL TABLE"), plan)
                    XCTAssertTrue(plan.contains(threshold == 1 ? "thread_by_date" : "SEARCH t USING INTEGER PRIMARY KEY"), plan)
                }
            }
        }
    }

    func testCommonWordsWalkThreadsNewestFirstAndRareWordsStartFromTheirMatches() async throws {
        let reader = try await makeReader()
        let plans = try await reader.stores.index.read { db in
            try ["budget", "6000"].map { text -> String in
                let query = MailLocalSearchQuery(text: text, account: "a@example.com")
                let statement = try XCTUnwrap(MailIndexReader.searchStatement(query, in: db, newestFirstFrom: 1000))
                return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
        XCTAssertTrue(plans[0].contains("SEARCH t USING INDEX thread_by_date"), plans[0])
        XCTAssertFalse(plans[0].contains("FOR DISTINCT"), plans[0])
        XCTAssertEqual(plans[0].components(separatedBy: "TEMP B-TREE FOR ORDER BY").count - 1, 1, plans[0])
        XCTAssertTrue(plans[1].contains("SCAN mail_header_search VIRTUAL TABLE"), plans[1])
        XCTAssertFalse(plans[1].contains("thread_by_date"), plans[1])
    }

    func testSearchCostAtRetainedHistoryScale() async throws {
        let budget = CostBudget(self)
        let reader = try await makeReader(count: 180000)
        var measurements: [String: [Double]] = [:]
        for term in ["180000", "budget"] {
            var values: [Double] = [], referenceValues: [Double] = []
            for trial in 0..<8 {
                var ids: [Int64] = []
                for reference in (trial % 2 == 0 ? [true, false] : [false, true]) {
                    let start = ContinuousClock.now
                    let query = MailLocalSearchQuery(text: term, account: nil)
                    let rows = try await (reference ? reader.searchReference(query) : reader.search(query))
                    let duration = start.duration(to: .now).components
                    let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                    if reference { referenceValues.append(ms) } else { values.append(ms) }
                    XCTAssertEqual(rows.count, term == "budget" ? 50 : 1)
                    if !ids.isEmpty { XCTAssertEqual(rows.map(\.threadPK), ids) }
                    ids = rows.map(\.threadPK)
                }
            }
            measurements[term] = values
            measurements[term + "-reference"] = referenceValues
        }
        if let path = ProcessInfo.processInfo.environment["MAIL_SEARCH_BENCHMARK_OUTPUT"] {
            let data = try JSONSerialization.data(withJSONObject: ["messages": 180000, "samplesMS": measurements,
                "scope": "Mac disk query component; first query then seven warm samples, no UI or eviction acceptance"], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(filePath: path))
        }
        for (term, samples) in measurements.sorted(by: { $0.key < $1.key }) where !term.hasSuffix("-reference") {
            budget.expect(samples, below: 100, "Search \(term) exceeded local UI ceiling before rendering")
        }
        try budget.finish()
    }

    func testLiteralQueryDoesNotExecuteFTSOperators() {
        XCTAssertEqual(MailLocalSearchQuery(text: "red OR blue*", account: nil).match, "\"red\"* AND \"OR\"* AND \"blue\"*")
        XCTAssertNil(MailLocalSearchQuery(text: "   ", account: nil).match)
    }

    func testUnchangedPreparedAndAttachmentUpdatesDoNotDirtyRankedIndex() async throws {
        let stores = try await makeReader(count: 4).stores
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET fts_state=2 WHERE msg_pk=2")
        }
        let bodyData = try MailBlobCodec.encode(Data("{}".utf8))
        let textData = try MailBlobCodec.encode(Data("unchangedpassage".utf8))
        let structData = try MailBlobCodec.encode(Data(#"{"attachments":[{"partID":"1","name":"invoice.pdf","isInline":false}]}"#.utf8))
        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO prepared(account,gmail_id,prep_version,body,text,bytes,made_at,source_rev)
                VALUES ('a@example.com','m2',16,?,?,10,1,1)
                """, arguments: [bodyData, textData])
            try db.execute(sql: """
                INSERT INTO attachment(account,gmail_id,part_id,filename,inline)
                VALUES ('a@example.com','m2','1','invoice.pdf',0)
                """)
            try db.execute(sql: """
                INSERT INTO content(account,gmail_id,thread_id,internal_date,fts_rowid,headers,structure,level,bytes,stored_at,opened_at)
                VALUES ('a@example.com','m2','t2',1,2,x'',?,2,0,1,1)
                """, arguments: [structData])
            try MailCloudText.store([("a@example.com", "m2", [.init(partId: "1", name: "invoice.pdf", text: "unchanged attachment")])], in: db)
        }
        let ranked = MailRankedIndex(stores)
        try await ranked.synchronize()

        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO prepared(account,gmail_id,prep_version,body,text,bytes,made_at,source_rev)
                VALUES ('a@example.com','m2',17,?,?,10,2,1)
                ON CONFLICT(account,gmail_id) DO UPDATE SET prep_version=excluded.prep_version,
                    body=excluded.body,text=excluded.text,bytes=excluded.bytes,made_at=excluded.made_at,source_rev=excluded.source_rev
                """, arguments: [bodyData, textData])
            try db.execute(sql: "UPDATE attachment SET filename='invoice.pdf', inline=0 WHERE account='a@example.com' AND gmail_id='m2'")
            try db.execute(sql: "UPDATE content SET structure=? WHERE account='a@example.com' AND gmail_id='m2'", arguments: [structData])
            try MailCloudText.store([("a@example.com", "m2", [.init(partId: "1", name: "invoice.pdf", text: "unchanged attachment")])], in: db)
        }
        let dirtyAfterNoOp = try await stores.blobs.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_blob_dirty") }
        XCTAssertEqual(dirtyAfterNoOp, 0)

        let updatedText = try MailBlobCodec.encode(Data("updatedpassage".utf8))
        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE prepared SET text=? WHERE account='a@example.com' AND gmail_id='m2'", arguments: [updatedText])
        }
        let dirtyAfterChange = try await stores.blobs.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_blob_dirty") }
        XCTAssertEqual(dirtyAfterChange, 1)
        try await ranked.synchronize()
        let found = try await ranked.top("updatedpassage", allowed: ["a@example.com"])
        XCTAssertEqual(found?.map(\.threadPK), [2])
    }

    @MainActor func testStoppedRankedIndexPausesCleanlyWithoutSpinLoop() async throws {
        let stores = try await makeReader(count: 4).stores
        var changeCalls = 0
        let ranked = MailRankedIndex(stores, pace: { .stopped })
        let search = MailGmailSearch(
            stores: stores,
            ranked: ranked,
            dependencies: .init(
                api: MailGmailSearchTests.Gmail(),
                token: { _ in throw GmailError.networkDisabled },
                store: { _, _ in },
                accounts: { ["a@example.com"] },
                changed: { changeCalls += 1 }
            )
        )
        let synced = try await ranked.synchronize()
        XCTAssertFalse(synced)
        let ready = await ranked.ready
        XCTAssertFalse(ready)
        let remainingDirty = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_dirty") }
        XCTAssertEqual(remainingDirty, 4)

        search.warm()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(changeCalls, 0)
    }

    func testRankedIndexPacesAndAmortizesBatchCommits() async throws {
        let count = 300
        let stores = try await makeReader(count: count).stores
        final class RecordedSleeps: @unchecked Sendable {
            let lock = NSLock()
            var values: [TimeInterval] = []
        }
        let sleeps = RecordedSleeps()
        let pace = MailWorkPace.paced(share: 0.2)
        let ranked = MailRankedIndex(
            stores,
            pace: { pace },
            sleep: { delay in sleeps.lock.withLock { sleeps.values.append(delay) } }
        )
        let buildStart = ContinuousClock.now
        let synced = try await ranked.synchronize()
        let buildDuration = buildStart.duration(to: .now).components
        let buildMS = Double(buildDuration.seconds) * 1000 + Double(buildDuration.attoseconds) / 1e15
        XCTAssertTrue(synced)
        let buildSleeps = sleeps.lock.withLock {
            let count = sleeps.values.count
            sleeps.values.removeAll()
            return count
        }
        XCTAssertEqual(buildSleeps, 2)

        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET snippet='revised planning'")
        }
        let updateStart = ContinuousClock.now
        let updated = try await ranked.synchronize()
        let updateDuration = updateStart.duration(to: .now).components
        let updateMS = Double(updateDuration.seconds) * 1000 + Double(updateDuration.attoseconds) / 1e15
        XCTAssertTrue(updated)
        let batchSleeps = sleeps.lock.withLock { sleeps.values }
        XCTAssertEqual(batchSleeps.count, 1)
        let remainingDirty = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_dirty") }
        XCTAssertEqual(remainingDirty, 0)
        print("RANKED_PACE_BENCHMARK docs=\(count) build_ms=\(String(format: "%.1f", buildMS)) update_ms=\(String(format: "%.1f", updateMS)) commit_cycles_before_128=3 commit_cycles_after_1024=\(batchSleeps.count)")
    }

    @MainActor func testSnapshotReturnsRankedResultsDuringActiveSyncAndPacingSleep() async throws {
        final class SleepGate: @unchecked Sendable {
            private let lock = NSLock()
            private var entered = false
            private var released = false
            private var enteredWaiter: CheckedContinuation<Void, Never>?
            private var releaseWaiter: CheckedContinuation<Void, Never>?

            func pause() async {
                await withCheckedContinuation { continuation in
                    let alreadyReleased: Bool = lock.withLock {
                        entered = true
                        enteredWaiter?.resume()
                        enteredWaiter = nil
                        if released { return true }
                        releaseWaiter = continuation
                        return false
                    }
                    if alreadyReleased { continuation.resume() }
                }
            }

            func waitUntilPaused() async {
                await withCheckedContinuation { continuation in
                    let alreadyEntered: Bool = lock.withLock {
                        if entered { return true }
                        enteredWaiter = continuation
                        return false
                    }
                    if alreadyEntered { continuation.resume() }
                }
            }

            func release() {
                let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                    released = true
                    let current = releaseWaiter
                    releaseWaiter = nil
                    return current
                }
                waiter?.resume()
            }
        }

        let reader = try await makeReader(count: 40), stores = reader.stores
        let gate = SleepGate()
        final class GateArmed: @unchecked Sendable {
            let lock = NSLock()
            var armed = false
        }
        let armed = GateArmed()
        let ranked = MailRankedIndex(
            stores,
            pace: { .paced(share: 0.2) },
            sleep: { _ in
                if armed.lock.withLock({ armed.armed }) {
                    await gate.pause()
                }
            }
        )
        try await ranked.synchronize()
        armed.lock.withLock { armed.armed = true }

        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET snippet='updated budget planning' WHERE msg_pk=2")
        }

        let search = MailGmailSearch(
            stores: stores,
            ranked: ranked,
            dependencies: .init(
                api: MailGmailSearchTests.Gmail(),
                token: { _ in throw GmailError.networkDisabled },
                store: { _, _ in },
                accounts: { [] },
                changed: {}
            )
        )
        search.warm()
        await gate.waitUntilPaused()

        try await stores.index.write { db in
            try db.execute(sql: """
                INSERT INTO thread(thread_pk,account_pk,gmail_id,tie,last_date,subject,people,recipients)
                VALUES (99,1,'t99',99,99999,'Newly arrived budget','[]','[]');
                INSERT INTO message(msg_pk,account_pk,gmail_id,thread_pk,subject,snippet,from_addr,recipients)
                VALUES (99,1,'m99',99,'Newly arrived budget','newlyarrived planning','sender@example.com','{}');
                """)
        }

        let allowed: Set<String> = ["a@example.com"]
        let budgetScope = MailScope(place: .search("budget"))
        let duringSync = try await search.snapshot(budgetScope, limit: 50, fresh: true, allowedAccounts: allowed, through: 0) {
            MailRowMapper.row($0, labels: [], reason: nil, in: budgetScope)
        }
        XCTAssertTrue(duringSync.rows.contains { $0.key.group == -1 })
        XCTAssertTrue(duringSync.rows.contains { $0.id.thread == "t99" && $0.key.group == 0 })

        let freshScope = MailScope(place: .search("newlyarrived"))
        let dirtyOnly = try await search.snapshot(freshScope, limit: 20, fresh: true, allowedAccounts: allowed, through: 0) {
            MailRowMapper.row($0, labels: [], reason: nil, in: freshScope)
        }
        XCTAssertEqual(dirtyOnly.rows.map(\.id.thread), ["t99"])
        XCTAssertEqual(dirtyOnly.rows.first?.key.group, 0)

        gate.release()
        for _ in 0..<50 {
            let remaining = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM ranked_dirty") } ?? 0
            if remaining == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let afterSync = try await search.snapshot(freshScope, limit: 20, fresh: true, allowedAccounts: allowed, through: 0) {
            MailRowMapper.row($0, labels: [], reason: nil, in: freshScope)
        }
        XCTAssertEqual(afterSync.rows.first?.id.thread, "t99")
        XCTAssertEqual(afterSync.rows.first?.key.group, -1)
    }

    func testDirtyRenameAndDeleteExcludedFromPageBeforeSyncCommits() async throws {
        let stores = try await makeReader(count: 6).stores
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET subject='Legacyreport unique' WHERE msg_pk=4")
        }
        try await stores.blobs.write { db in
            try db.execute(sql: "INSERT INTO attachment(account,gmail_id,part_id,filename) VALUES ('a@example.com','m2','1','expense-report.pdf')")
        }
        let ranked = MailRankedIndex(stores)
        try await ranked.synchronize()

        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE attachment SET filename='itinerary.txt' WHERE account='a@example.com' AND gmail_id='m2'")
        }
        try await stores.index.write { db in
            try db.execute(sql: "DELETE FROM message WHERE msg_pk=4")
        }

        let renamed = try await ranked.page("expense-report.pdf", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertNotNil(renamed)
        XCTAssertTrue(renamed?.rows.isEmpty == true)
        XCTAssertEqual(renamed?.needsSync, true)

        let deleted = try await ranked.page("legacyreport", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertNotNil(deleted)
        XCTAssertTrue(deleted?.rows.isEmpty == true)
        XCTAssertEqual(deleted?.needsSync, true)

        let clean = try await ranked.page("budget", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertNotNil(clean)
        XCTAssertEqual(clean?.needsSync, true)
        XCTAssertTrue(clean?.ids.contains(6) == true)
        XCTAssertFalse(clean?.ids.contains(2) == true)
        XCTAssertFalse(clean?.ids.contains(4) == true)
    }

    func testDirtyLookupQueriesUsePrimaryKeyIndexes() async throws {
        let stores = try await makeReader(count: 10).stores
        let plans = try await stores.searchReader.read { db in
            try MailRankedIndex.dirtyQueryStatements([1, 2, 3]).map { statement in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
                    .map { $0["detail"] as String }
                    .joined(separator: "\n")
            }
        }
        XCTAssertEqual(plans.count, 2)
        XCTAssertTrue(plans[0].contains("SEARCH") && plans[0].contains("PRIMARY KEY"), plans[0])
        XCTAssertFalse(plans[0].contains("SCAN"), plans[0])
        XCTAssertTrue(plans[1].contains("SEARCH") && plans[1].contains("PRIMARY KEY"), plans[1])
        XCTAssertFalse(plans[1].contains("SCAN"), plans[1])
        XCTAssertFalse(plans[1].contains("TEMP B-TREE"), plans[1])
    }

    func testConcurrentRankedReadsAndSynchronizeCommitsStress() async throws {
        let stores = try await makeReader(count: 120).stores
        let ranked = MailRankedIndex(stores)
        try await ranked.synchronize()

        let writerTask = Task {
            for round in 1...6 {
                let startID = (round - 1) * 15 + 1
                let endID = startID + 14
                try await stores.index.write { db in
                    try db.execute(
                        sql: "UPDATE message SET snippet=? WHERE msg_pk BETWEEN ? AND ?",
                        arguments: ["budget round \(round)", startID, endID]
                    )
                }
                _ = try await ranked.synchronize()
            }
        }

        try await withThrowingTaskGroup(of: Int.self) { group in
            for worker in 0..<4 {
                group.addTask {
                    let account = worker % 2 == 0 ? "a@example.com" : "b@example.com"
                    var completed = 0
                    for step in 0..<25 {
                        let term = step % 2 == 0 ? "budget" : "project"
                        let page = try await ranked.page(term, allowed: [account], before: nil, limit: 20)
                        XCTAssertNotNil(page)
                        XCTAssertTrue(page?.rows.allSatisfy { $0.account == account } == true)
                        completed += 1
                    }
                    return completed
                }
            }
            var total = 0
            for try await count in group { total += count }
            XCTAssertEqual(total, 100)
        }
        try await writerTask.value
    }

    func testConcurrentSearchLatencyUnderDailyChurnBenchmark() async throws {
        let stores = try await makeReader(count: 2_000).stores
        let ranked = MailRankedIndex(
            stores,
            pace: { .paced(share: 0.2) },
            sleep: { _ in try await Task.sleep(for: .milliseconds(20)) }
        )
        try await ranked.synchronize()

        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET snippet='daily churn budget' WHERE msg_pk <= 1024")
        }

        let syncTask = Task { try await ranked.synchronize() }
        var samples: [Double] = []
        samples.reserveCapacity(30)
        for _ in 0..<30 {
            let start = ContinuousClock.now
            let page = try await ranked.page("budget", allowed: ["a@example.com"], before: nil, limit: 50)
            let elapsed = start.duration(to: .now).components
            let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
            XCTAssertNotNil(page)
            XCTAssertFalse(page?.rows.isEmpty == true)
            samples.append(ms)
        }
        _ = try await syncTask.value

        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Double {
            let index = min(sorted.count - 1, max(0, Int(ceil(p * Double(sorted.count))) - 1))
            return sorted[index]
        }
        let p50 = percentile(0.50)
        let p95 = percentile(0.95)
        let p99 = percentile(0.99)
        let maxMS = sorted.last ?? 0
        print("RANKED_CONCURRENT_BENCHMARK samples=\(sorted.count) p50_ms=\(String(format: "%.2f", p50)) p95_ms=\(String(format: "%.2f", p95)) p99_ms=\(String(format: "%.2f", p99)) max_ms=\(String(format: "%.2f", maxMS))")
        XCTAssertLessThan(maxMS, 100)
    }

    func testAdditiveBodyEnrichmentDestructiveEditAndBackgroundReleaseStayConsistent() async throws {
        let stores = try await makeReader(count: 6).stores
        let ranked = MailRankedIndex(stores)
        try await ranked.synchronize()

        try await stores.blobs.write { db in
            let body = try MailBlobCodec.encode(Data("quarterly blueprint addendum".utf8))
            try db.execute(sql: """
                INSERT INTO prepared(account, gmail_id, prep_version, body, text, bytes, made_at)
                VALUES ('a@example.com', 'm2', 1, ?, ?, 28, 1)
                """, arguments: [body, body])
            try db.execute(sql: """
                INSERT INTO attachment(account, gmail_id, part_id, filename)
                VALUES ('a@example.com', 'm2', '1', 'roadmap.pdf')
                """)
        }
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET fts_state = 2 WHERE msg_pk = 2")
        }
        try await ranked.synchronize()

        let bodyHit = try await ranked.page("blueprint", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(bodyHit?.rows.map(\.thread), ["t2"])
        let attachmentHit = try await ranked.page("roadmap.pdf", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(attachmentHit?.rows.map(\.thread), ["t2"])

        try await stores.blobs.write { db in
            try db.execute(sql: "UPDATE attachment SET filename = 'voyager-manifest.txt' WHERE account = 'a@example.com' AND gmail_id = 'm2'")
        }
        try await ranked.synchronize()

        let oldNameHit = try await ranked.page("roadmap", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(oldNameHit?.rows.map(\.thread), [])
        let newNameHit = try await ranked.page("voyager-manifest.txt", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(newNameHit?.rows.map(\.thread), ["t2"])

        await ranked.releaseForBackground()
        let readyWhileReleased = await ranked.ready
        XCTAssertFalse(readyWhileReleased)
        let whileReleased = try await ranked.page("blueprint", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertNil(whileReleased)

        try await ranked.synchronize()
        let reopenedBody = try await ranked.page("blueprint", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(reopenedBody?.rows.map(\.thread), ["t2"])
        let reopenedFile = try await ranked.page("voyager-manifest.txt", allowed: ["a@example.com"], before: nil, limit: 20)
        XCTAssertEqual(reopenedFile?.rows.map(\.thread), ["t2"])
    }
}
