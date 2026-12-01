#if !BANANA_PUBLIC
import Foundation
import GRDB

/// Derived rows are written inside MailWriter's index transaction, after durable intent.
/// Callers supply the complete effective facts for this thread, not a partial network page.
enum MailIndexWriter {
    enum Failure: Error { case transactionRequired, missingThread }

    @discardableResult
    static func rebuildThread(_ threadPK: Int64, facts: [MessageFacts], myAddresses: Set<String>,
                              splits: [MailSplit] = [],
                              matches: (MailSplit, [MessageFacts]) -> Bool = { _, _ in false },
                              reuseStatements: Bool = true,
                              in db: Database) throws -> MailStoreChange {
        guard db.isInsideTransaction else { throw Failure.transactionRequired }
        func statement(_ sql: String) throws -> Statement {
            try reuseStatements ? db.cachedStatement(sql: sql) : db.makeStatement(sql: sql)
        }
        guard let thread = try Row.fetchOne(statement("""
            SELECT t.account_pk, t.tie, a.email, t.gmail_id FROM thread t
            JOIN account a ON a.account_pk=t.account_pk WHERE t.thread_pk=?
            """), arguments: [threadPK]) else { throw Failure.missingThread }
        let accountPK: Int64 = thread[0], tie: Int64 = thread[1], account: String = thread[2]
        let gmailID: String = thread[3]
        var changedViews = Set(try String.fetchAll(statement("""
            SELECT v.key FROM view v JOIN view_thread vt ON vt.view_pk=v.view_pk WHERE vt.thread_pk=?
            """), arguments: [threadPK]))
        let summary = ThreadSummaryRules.summarise(facts, myAddresses: myAddresses)
        let memberships = ViewMembershipRules.memberships(facts, account: account, splits: splits,
            matches: matches, myAddresses: myAddresses)
        var labelPKs: [Int64] = []
        var labelsChanged = false
        for id in summary.labels.sorted() {
            // Listing labels can arrive before labels.list. Keep existing names/colors intact.
            let kind = SystemLabel(rawValue: id) == nil ? 1 : 0
            try statement("INSERT OR IGNORE INTO label(account_pk,gmail_id,name,kind) VALUES (?,?,?,?)").execute(
                           arguments: [accountPK, id, id, kind])
            labelsChanged = labelsChanged || db.changesCount > 0
            if let pk = try Int64.fetchOne(statement("SELECT label_pk FROM label WHERE account_pk=? AND gmail_id=?"),
                                          arguments: [accountPK, id]) { labelPKs.append(pk) }
        }
        let encoder = JSONEncoder()
        let people = String(decoding: try encoder.encode(summary.people), as: UTF8.self)
        let recipients = String(decoding: try encoder.encode(summary.recipients), as: UTF8.self)
        let labels = labelPKs.sorted().map(String.init).joined(separator: ",")
        // Attention is independently owned; summarising mail must not erase it. The snooze times
        // are the labels' (section 8), so they are summarised with everything else.
        try statement("""
            UPDATE thread SET last_date=?,message_count=?,fetched_count=?,unread_count=?,flags=?,
              subject=?,snippet=?,people=?,people_total=?,recipients=?,recipients_total=?,labels=?,pending=?,
              wake_at=?,returned_at=?
            WHERE thread_pk=?
            """).execute(arguments: [summary.lastDate, summary.messageCount, summary.fetchedCount,
                summary.unreadCount, summary.flags.rawValue, summary.subject, summary.snippet,
                people, summary.peopleTotal, recipients, summary.recipientsTotal, labels, summary.pending,
                summary.wakeAt, summary.returnedAt, threadPK])
        try statement("DELETE FROM view_thread WHERE thread_pk=?").execute(arguments: [threadPK])
        for membership in memberships {
            let key = try MailIndexReader.viewKey(membership.view)
            changedViews.insert(key)
            let kind: Int
            switch membership.view {
            case .label: kind = 0
            case .unified: kind = 1
            case .allMail: kind = 2
            case .split: kind = 3
            default: kind = 4
            }
            try statement("INSERT OR IGNORE INTO view(key,kind) VALUES (?,?)").execute(arguments: [key, kind])
            try statement("""
                INSERT INTO view_thread(view_pk,sort_key,tie,thread_pk,unread)
                SELECT view_pk,?,?,?,? FROM view WHERE key=?
                """).execute(arguments: [membership.sortKey, tie, threadPK, membership.unread, key])
        }
        return MailStoreChange(viewKeys: changedViews,
            conversations: [MailConversationID(account: account, thread: gmailID)], labelsChanged: labelsChanged)
    }

    /// Removes a stale cached Gmail `DRAFT` message once the local draft has been sent or deleted
    /// and rebuilds its thread summary so `.hasDraft` clears immediately without waiting for resync.
    static func pruneConsumedDraftMessage(account: String, gmailID: String, myAddresses: Set<String>,
                                          in db: Database) throws -> MailStoreChange {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT m.msg_pk, m.thread_pk FROM message m
            JOIN account a ON a.account_pk=m.account_pk
            WHERE a.email=? AND m.gmail_id=?
              AND EXISTS (
                  SELECT 1 FROM message_label ml JOIN label l ON l.label_pk=ml.label_pk
                  WHERE ml.msg_pk=m.msg_pk AND l.gmail_id='DRAFT'
              )
            """, arguments: [account.lowercased(), gmailID]) else { return MailStoreChange() }
        let msgPK: Int64 = row[0], threadPK: Int64 = row[1]
        for table in ["message_label", "overlay", "verify_queue", "enum_mark", "held_removal"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE msg_pk=?", arguments: [msgPK])
        }
        try db.execute(sql: "DELETE FROM message WHERE msg_pk=?", arguments: [msgPK])
        return try rebuildThread(threadPK,
            facts: MailMessageImporter.facts(threadPK: threadPK, in: db),
            myAddresses: myAddresses, in: db)
    }
}

#endif
