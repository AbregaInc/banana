#if !BANANA_PUBLIC
import Foundation
import GRDB

final class MailIntentStore: MailWriterLog, @unchecked Sendable {
    enum Failure: Error { case invalidGroup, newerSchema, corruptSequence }
    private let queue: DatabaseQueue
    private let checkpointer: MailLogCheckpointer
    private let checkpointLock = NSLock()
    let attachmentDirectory: URL

    init(directories: MailDirectories) throws {
        attachmentDirectory = directories.intentAttachments
        queue = try MailStores.openIntentQueue(at: directories.intentDatabase)
        checkpointer = MailLogCheckpointer(logPath: directories.intentDatabase.path(percentEncoded: false) + "-wal")
        var migrations = DatabaseMigrator()
        migrations.registerMigration("v1-label-intents") { db in
            try db.execute(sql: """
                CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT NOT NULL) WITHOUT ROWID;
                INSERT INTO meta VALUES('next_seq','1');
                CREATE TABLE label_intent(
                    account TEXT NOT NULL,gmail_msg_id TEXT NOT NULL,label_ref TEXT NOT NULL,
                    want INTEGER NOT NULL,seq INTEGER NOT NULL,sent_seq INTEGER,group_seq INTEGER NOT NULL,
                    origin INTEGER NOT NULL DEFAULT 0,state INTEGER NOT NULL DEFAULT 0,
                    attempts INTEGER NOT NULL DEFAULT 0,next_attempt_at INTEGER,failure TEXT,
                    created_at INTEGER NOT NULL,delivered_at INTEGER,
                    PRIMARY KEY(account,gmail_msg_id,label_ref)) WITHOUT ROWID;
                CREATE INDEX label_intent_by_state ON label_intent(state,account,seq);
                CREATE TABLE change_group(group_seq INTEGER PRIMARY KEY,account TEXT NOT NULL,
                    change TEXT NOT NULL,conversations INTEGER NOT NULL,created_at INTEGER NOT NULL);
                """)
        }
        migrations.registerMigration("v2-inverse-action-groups") { db in
            try db.execute(sql: "ALTER TABLE change_group ADD COLUMN is_undo INTEGER NOT NULL DEFAULT 0")
        }
        migrations.registerMigration("v3-intent-group-lookup") { db in
            try db.execute(sql: "CREATE INDEX label_intent_by_group ON label_intent(group_seq)")
        }
        migrations.registerMigration("v4-staged-bulk-intents") { db in
            try db.execute(sql: """
                CREATE TABLE action_stage(
                    stage TEXT NOT NULL,account TEXT NOT NULL,thread TEXT NOT NULL,
                    gmail_msg_id TEXT NOT NULL,label_ref TEXT NOT NULL,want INTEGER NOT NULL,
                    previous INTEGER NOT NULL,origin INTEGER NOT NULL,replaced INTEGER,
                    PRIMARY KEY(stage,account,gmail_msg_id,label_ref)) WITHOUT ROWID;
                CREATE TABLE action_inverse(
                    group_seq INTEGER NOT NULL,account TEXT NOT NULL,thread TEXT NOT NULL,
                    gmail_msg_id TEXT NOT NULL,label_ref TEXT NOT NULL,want INTEGER NOT NULL,replaced INTEGER,
                    PRIMARY KEY(group_seq,account,gmail_msg_id,label_ref)) WITHOUT ROWID;
                CREATE INDEX action_stage_by_thread ON action_stage(stage,account,thread);
                CREATE INDEX action_inverse_by_thread ON action_inverse(group_seq,account,thread);
                """)
        }
        migrations.registerMigration("v5-removal-review-intents") { db in
            try db.execute(sql: """
                CREATE TABLE removal_review(id TEXT PRIMARY KEY,account TEXT NOT NULL,
                    choice TEXT,state INTEGER NOT NULL DEFAULT 0,total INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL) WITHOUT ROWID;
                CREATE TABLE removal_review_item(review TEXT NOT NULL,gmail_id TEXT NOT NULL,
                    PRIMARY KEY(review,gmail_id)) WITHOUT ROWID;
                CREATE UNIQUE INDEX removal_review_pending_account ON removal_review(account) WHERE state=1;
                """)
        }
        MailLegacySchema.registerIntent(in: &migrations)
        migrations.registerMigration("v6-draft-outbox") { db in
            try db.execute(sql: """
                CREATE TABLE draft_outbox(scope TEXT NOT NULL,local_id TEXT NOT NULL,
                    account TEXT NOT NULL,remote_id TEXT,last_seen_scan TEXT,generation INTEGER NOT NULL,payload BLOB NOT NULL,
                    state TEXT NOT NULL,dirty INTEGER NOT NULL,conversation TEXT NOT NULL,sort_key INTEGER NOT NULL,tie INTEGER NOT NULL,
                    PRIMARY KEY(scope,local_id)) WITHOUT ROWID;
                CREATE UNIQUE INDEX draft_outbox_remote ON draft_outbox(scope,account,remote_id) WHERE remote_id IS NOT NULL;
                CREATE INDEX draft_outbox_account ON draft_outbox(scope,account,local_id);
                CREATE INDEX draft_outbox_page ON draft_outbox(scope,state,sort_key DESC,tie DESC);
                CREATE INDEX draft_outbox_pending ON draft_outbox(scope,local_id) WHERE dirty=1;
                """)
        }
        migrations.registerMigration("v7-legacy-beta-import") { db in
            try db.execute(sql: "CREATE TABLE legacy_draft_import(id TEXT PRIMARY KEY,scope TEXT NOT NULL) WITHOUT ROWID")
        }
        migrations.registerMigration("v8-sender-policy") { db in
            try db.execute(sql: "CREATE TABLE sender_policy_intent(account TEXT NOT NULL,sender TEXT NOT NULL,record BLOB NOT NULL,pending INTEGER NOT NULL,retry_at REAL NOT NULL,PRIMARY KEY(account,sender)) WITHOUT ROWID")
            try db.execute(sql: "CREATE INDEX sender_policy_pending ON sender_policy_intent(account,pending,retry_at)")
        }
        migrations.registerMigration("v9-inbox-drafts") { db in
            try db.execute(sql: """
                CREATE INDEX draft_outbox_inbox ON draft_outbox(scope,account,conversation)
                WHERE state IN ('editing','failed')
                """)
        }
        migrations.registerMigration("v10-draft-order-identity") { db in
            for row in try Row.fetchAll(db, sql: "SELECT scope, account, local_id FROM draft_outbox") {
                let scope: String = row["scope"], account: String = row["account"], id: String = row["local_id"]
                try db.execute(sql: "UPDATE draft_outbox SET tie=? WHERE scope=? AND local_id=?",
                               arguments: [MailMessageImporter.tie(account: account, thread: id), scope, id])
            }
        }
        migrations.registerMigration("v11-overnight-outcomes") { db in
            try db.execute(sql: """
                CREATE TABLE overnight_outcome(scope TEXT NOT NULL,account TEXT NOT NULL,conversation TEXT NOT NULL,
                    anchor TEXT NOT NULL,payload BLOB NOT NULL,PRIMARY KEY(scope,account,conversation)) WITHOUT ROWID
                """)
        }
        migrations.registerMigration("v12-draft-outbox-conversation") { db in
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS draft_outbox_conversation ON draft_outbox(scope,account,conversation)
                """)
        }
        guard try queue.read({ try !migrations.hasBeenSuperseded($0) }) else { throw Failure.newerSchema }
        try migrations.migrate(queue)
    }

    func senderPolicy(account: String, sender: String) async throws -> MailSenderPolicyRecord? {
        try await queue.read { db in
            try Data.fetchOne(db, sql: "SELECT record FROM sender_policy_intent WHERE account=? AND sender=?",
                arguments: [account.lowercased(), sender.lowercased()]).map { try JSONDecoder().decode(MailSenderPolicyRecord.self, from: $0) }
        }
    }
    func observeSenderPolicy(account: String, sender: String, remote: MailSenderPolicyRemote, expectedOperation: String?) async throws {
        try await queue.write { db in
            let current = try Data.fetchOne(db, sql: "SELECT record FROM sender_policy_intent WHERE account=? AND sender=?", arguments: [account,sender])
                .map { try JSONDecoder().decode(MailSenderPolicyRecord.self, from: $0) }
            guard current?.operation == expectedOperation, current?.pending != true,
                  remote.revision >= (current?.remote?.revision ?? 0) else { return }
            var value = current ?? MailSenderPolicyRecord(account: account, sender: sender, want: remote.blocked,
                operation: UUID().uuidString, remote: nil, expectedRevision: nil, pending: false, failed: false, retryAt: .distantPast)
            if value.failed { value.failed = !value.confirmsEffect(remote) }
            else { value.want = remote.blocked }
            value.remote = remote
            if !value.failed { value.expectedRevision = nil }
            if current != value { try Self.saveSenderPolicy(value, db: db) }
        }
    }
    func queueSenderPolicy(account: String, sender: String, blocked: Bool) async throws {
        try await queue.write { db in
            let old = try Data.fetchOne(db, sql: "SELECT record FROM sender_policy_intent WHERE account=? AND sender=?", arguments: [account,sender])
                .map { try JSONDecoder().decode(MailSenderPolicyRecord.self, from: $0) }
            let value = MailSenderPolicyRecord(account: account, sender: sender, want: blocked, operation: UUID().uuidString,
                remote: old?.remote, expectedRevision: nil, pending: true, failed: false, retryAt: .distantPast)
            try Self.saveSenderPolicy(value, db: db)
        }
    }
    func nextSenderPolicy(account: String, at: Date) async throws -> MailSenderPolicyRecord? {
        try await queue.read { db in
            try Data.fetchOne(db, sql: "SELECT record FROM sender_policy_intent WHERE account=? AND pending=1 AND retry_at<=? ORDER BY retry_at,sender LIMIT 1",
                arguments: [account,at.timeIntervalSince1970]).map { try JSONDecoder().decode(MailSenderPolicyRecord.self, from: $0) }
        }
    }
    func nextSenderPolicyAttempt(account: String) async throws -> Date? {
        try await queue.read { db in
            try Double.fetchOne(db, sql: "SELECT MIN(retry_at) FROM sender_policy_intent WHERE account=? AND pending=1", arguments: [account])
                .map(Date.init(timeIntervalSince1970:))
        }
    }
    @discardableResult func attemptSenderPolicy(_ record: MailSenderPolicyRecord, remote: MailSenderPolicyRemote) async throws -> Bool {
        try await updateSenderPolicy(record) { $0.remote = remote; $0.expectedRevision = remote.revision }
    }
    func settleSenderPolicy(_ record: MailSenderPolicyRecord, remote: MailSenderPolicyRemote, failed: Bool = false) async throws {
        _ = try await updateSenderPolicy(record) { $0.remote = remote; $0.pending = false; $0.failed = failed }
    }
    func failSenderPolicy(_ record: MailSenderPolicyRecord, permanent: Bool, retryAt: Date) async throws {
        _ = try await updateSenderPolicy(record) { $0.pending = !permanent; $0.failed = permanent; $0.retryAt = retryAt }
    }
    private func updateSenderPolicy(_ expected: MailSenderPolicyRecord,
                                    change: @escaping @Sendable (inout MailSenderPolicyRecord) -> Void) async throws -> Bool {
        try await queue.write { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT record FROM sender_policy_intent WHERE account=? AND sender=?", arguments: [expected.account,expected.sender]) else { return false }
            var current = try JSONDecoder().decode(MailSenderPolicyRecord.self, from: data)
            guard current.operation == expected.operation else { return false }
            let previous = current
            change(&current)
            if current != previous { try Self.saveSenderPolicy(current, db: db) }
            return true
        }
    }
    private static func saveSenderPolicy(_ value: MailSenderPolicyRecord, db: Database) throws {
        try db.execute(sql: "INSERT INTO sender_policy_intent(account,sender,record,pending,retry_at) VALUES(?,?,?,?,?) ON CONFLICT(account,sender) DO UPDATE SET record=excluded.record,pending=excluded.pending,retry_at=excluded.retry_at",
            arguments: [value.account,value.sender,try JSONEncoder().encode(value),value.pending,value.retryAt.timeIntervalSince1970])
    }

    func importLegacyDrafts(scope: String, accounts: Set<String>) async throws {
        guard !accounts.isEmpty else { return }
        let directory = attachmentDirectory
        var after = ""
        while true {
            let cursor = after
            let ids = try await queue.write { db -> [String] in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT id,account,state,record FROM draft WHERE id>?
                    AND NOT EXISTS(SELECT 1 FROM legacy_draft_import i WHERE i.id=draft.id)
                    ORDER BY id LIMIT 50
                    """, arguments: [cursor])
                for row in rows {
                    let id: String = row["id"], account: String = row["account"]
                    guard accounts.contains(account.lowercased()) else { continue }
                    let legacy = try JSONDecoder().decode(MailLegacyDraft.self, from: row["record"] as Data)
                    guard legacy.content.localID == id, legacy.content.account == account else { throw Failure.invalidGroup }
                    let record = try legacy.recovered(scope: scope, state: row["state"], attachmentsDirectory: directory)
                    let payload = try JSONEncoder().encode(record)
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO draft_outbox(scope,local_id,account,remote_id,generation,payload,state,dirty,conversation,sort_key,tie)
                        VALUES (?,?,?,?,?,?,?,?,?,?,?)
                        """, arguments: [scope,id,account,record.remote?.id,0,payload,record.state.rawValue,record.needsDelivery,
                            record.snapshot.conversation.thread,Int64(record.snapshot.editedAt.timeIntervalSince1970 * 1000),
                            MailMessageImporter.tie(account: account, thread: id)])
                    try db.execute(sql: "INSERT INTO legacy_draft_import VALUES (?,?)", arguments: [id,scope])
                }
                return rows.map { $0["id"] as String }
            }
            guard let last = ids.last else { return }
            after = last
        }
    }

    func draftRecord(scope: String, id: MailDraftID) async throws -> MailDraftRecord? {
        try await queue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM draft_outbox WHERE scope=? AND local_id=?", arguments: [scope, id.raw]) else { return nil }
            return try JSONDecoder().decode(MailDraftRecord.self, from: data)
        }
    }
    func draftRecord(scope: String, account: String, remoteID: String) async throws -> MailDraftRecord? {
        try await queue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM draft_outbox WHERE scope=? AND account=? AND remote_id=?", arguments: [scope, account, remoteID]) else { return nil }
            return try JSONDecoder().decode(MailDraftRecord.self, from: data)
        }
    }
    func markDraftSeen(scope: String, account: String, remoteID: String, scan: String) async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE draft_outbox SET last_seen_scan=? WHERE scope=? AND account=? AND remote_id=?", arguments: [scan, scope, account, remoteID])
        }
    }
    func unseenDraftRecords(scope: String, account: String, scan: String, after: String) async throws -> [MailDraftRecord] {
        try await queue.read { db in
            try Data.fetchAll(db, sql: "SELECT payload FROM draft_outbox WHERE scope=? AND account=? AND remote_id IS NOT NULL AND (last_seen_scan IS NULL OR last_seen_scan<>?) AND local_id>? AND state NOT IN ('sent','deleted') ORDER BY local_id LIMIT 50", arguments: [scope, account, scan, after]).map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
        }
    }
    func hasOutgoingWork() async throws -> Bool {
        try await queue.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM draft_outbox WHERE dirty=1 OR state IN ('held','sending','uncertain'))
                    OR EXISTS(SELECT 1 FROM label_intent WHERE state=0)
                    OR EXISTS(SELECT 1 FROM sender_policy_intent WHERE pending=1)
                """) ?? false
        }
    }
    func hasPendingDraftSends(scope: String) async throws -> Bool {
        try await queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM draft_outbox WHERE scope=? AND state IN ('held','sending','uncertain'))", arguments: [scope]) ?? false
        }
    }
    func draftRecords(scope: String, after: String = "", limit: Int = 50) async throws -> [MailDraftRecord] {
        try await queue.read { db in
            try Data.fetchAll(db, sql: "SELECT payload FROM draft_outbox WHERE scope=? AND local_id>? ORDER BY local_id LIMIT ?", arguments: [scope, after, min(100, max(1, limit))]).map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
        }
    }
    func pendingDraftRecords(scope: String, after: String = "") async throws -> [MailDraftRecord] {
        try await queue.read { db in
            try Data.fetchAll(db, sql: "SELECT payload FROM draft_outbox WHERE scope=? AND dirty=1 AND local_id>? ORDER BY local_id LIMIT 50", arguments: [scope, after]).map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
        }
    }
    private static let conversationDraftSQL = """
        SELECT payload FROM draft_outbox INDEXED BY draft_outbox_conversation WHERE scope=? AND account=? AND conversation=?
        AND state NOT IN ('sent','deleted')
        AND (state!='editing' OR json_extract(CAST(payload AS TEXT),'$.wantsDelete')=0)
        ORDER BY sort_key DESC,local_id DESC LIMIT 1
        """
    func draftForConversation(scope: String, conversation: MailConversationID) async throws -> MailDraftRecord? {
        try await queue.read { db in
            guard let data = try Data.fetchOne(db, sql: Self.conversationDraftSQL, arguments: [scope, conversation.account, conversation.thread]) else { return nil }
            return try JSONDecoder().decode(MailDraftRecord.self, from: data)
        }
    }
    private static let replyAnchor = """
        scope=? AND account=? AND conversation=?
        AND json_extract(CAST(payload AS TEXT),'$.snapshot.isReply')=1
        AND (json_extract(CAST(payload AS TEXT),'$.snapshot.replyToMessage.message')=?
          OR (json_extract(CAST(payload AS TEXT),'$.snapshot.replyToMessage') IS NULL
            AND json_extract(CAST(payload AS TEXT),'$.snapshot.inReplyTo')=?))
        """
    private static let existingReply = """
        SELECT EXISTS(SELECT 1 FROM draft_outbox INDEXED BY draft_outbox_conversation
          WHERE \(replyAnchor) AND state NOT IN ('deleted','sent'))
        """
    private static let editableReplySQL = """
        SELECT payload FROM draft_outbox INDEXED BY draft_outbox_conversation
        WHERE \(replyAnchor) AND state='editing'
        AND json_extract(CAST(payload AS TEXT), '$.snapshot.format')='banana'
        AND json_extract(CAST(payload AS TEXT), '$.conflict')=0
        AND json_extract(CAST(payload AS TEXT), '$.wantsDelete')=0
        ORDER BY sort_key DESC,local_id DESC LIMIT 1
        """
    func editableReply(scope: String, conversation: MailConversationID, message: MailMessageID, rfcID: String?) async throws -> MailDraftRecord? {
        try await queue.read { db in
            let data = try Data.fetchOne(db, sql: Self.editableReplySQL,
                arguments: [scope, conversation.account, conversation.thread, message.message, rfcID])
            return try data.map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
        }
    }
    func explainReplyLookups() async throws -> [String] {
        try await queue.read { db in
            try [Self.existingReply, Self.editableReplySQL].map { query in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + query,
                    arguments: ["scope", "noor@plan.example", "thread", "message", "<message@plan.example>"])
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
    }
    func conversationsWithDrafts(scope: String, among conversations: [MailConversationID]) async throws -> Set<MailConversationID> {
        try await draftStates(scope: scope, among: conversations).active
    }

    func draftStates(scope: String, among conversations: [MailConversationID]) async throws -> (active: Set<MailConversationID>, aiActive: Set<MailConversationID>, suppressed: Set<MailConversationID>) {
        guard !conversations.isEmpty else { return ([], [], []) }
        return try await queue.read { db in
            let statement = try db.makeStatement(sql: """
                SELECT local_id, state, json_extract(CAST(payload AS TEXT),'$.wantsDelete'),
                       json_extract(CAST(payload AS TEXT),'$.snapshot.receivedOvernight'),
                       json_extract(CAST(payload AS TEXT),'$.revision')=1 AND
                       json_extract(CAST(payload AS TEXT),'$.conflict')=0,
                       json_extract(CAST(payload AS TEXT),'$.snapshot.importRules') IS NULL AND
                       COALESCE(json_extract(CAST(payload AS TEXT),'$.snapshot.editToken'),'local')='local'
                FROM draft_outbox INDEXED BY draft_outbox_conversation
                WHERE scope=? AND account=? AND conversation=?
                """)
            var active = Set<MailConversationID>()
            var aiActive = Set<MailConversationID>()
            var suppressed = Set<MailConversationID>()
            for id in Set(conversations) {
                let rows = try Row.fetchAll(statement, arguments: [scope, id.account, id.thread])
                guard !rows.isEmpty else { continue }
                var hasActive = false
                var allActiveAreAI = true
                var hasNonActive = false
                for row in rows {
                    let localID: String = row[0]
                    let state: String = row[1]
                    let wantsDelete: Bool = (row[2] as Int?) == 1 || (row[2] as Bool?) == true
                    if (state == "editing" || state == "failed") && !wantsDelete {
                        hasActive = true
                        let received: Bool? = row[3]
                        let unchanged: Bool = row[4] ?? false
                        let original: Bool = row[5] ?? false
                        if !unchanged || !(received ?? (original && MailDraftID(raw: localID).isOvernightAI)) {
                            allActiveAreAI = false
                        }
                    } else if ["held", "sending", "uncertain", "sent", "deleted"].contains(state) || wantsDelete {
                        hasNonActive = true
                    }
                }
                if hasActive {
                    active.insert(id)
                    if allActiveAreAI { aiActive.insert(id) }
                } else if hasNonActive {
                    suppressed.insert(id)
                }
            }
            return (active, aiActive, suppressed)
        }
    }

    func explainDraftStatesQuery() async throws -> String {
        try await queue.read { db in
            let sql = """
                EXPLAIN QUERY PLAN
                SELECT local_id, state, json_extract(CAST(payload AS TEXT),'$.wantsDelete'),
                       json_extract(CAST(payload AS TEXT),'$.snapshot.receivedOvernight'),
                       json_extract(CAST(payload AS TEXT),'$.revision')=1 AND
                       json_extract(CAST(payload AS TEXT),'$.conflict')=0,
                       json_extract(CAST(payload AS TEXT),'$.snapshot.importRules') IS NULL AND
                       COALESCE(json_extract(CAST(payload AS TEXT),'$.snapshot.editToken'),'local')='local'
                FROM draft_outbox INDEXED BY draft_outbox_conversation
                WHERE scope=? AND account=? AND conversation=?
                """
            return try Row.fetchAll(db, sql: sql, arguments: ["account-context", "noor@plan.example", "thread"])
                .map { $0["detail"] as String }
                .joined(separator: "\n")
        }
    }

    private static func savedDraftPage(scope: String, account: String?, before: MailOrderKey?, limit: Int) -> (String, StatementArguments) {
        var predicates = "scope=?"
        var arguments: [DatabaseValueConvertible] = [scope]
        if let account {
            predicates += " AND account=?"
            arguments.append(account)
        }
        if let before {
            predicates += " AND (sort_key<? OR (sort_key=? AND tie<?))"
            arguments += [before.sortKey, before.sortKey, before.tie]
        }
        let select = "SELECT payload,sort_key,tie FROM draft_outbox INDEXED BY draft_outbox_page WHERE " + predicates
        let sql = """
        \(select) AND state='editing' AND json_extract(CAST(payload AS TEXT),'$.wantsDelete')=0
        UNION ALL
        \(select) AND state='failed'
        ORDER BY sort_key DESC,tie DESC LIMIT ?
        """
        return (sql, StatementArguments(arguments + arguments + [min(201, max(1, limit))]))
    }
    func explainSavedDraftLookups() async throws -> [String] {
        try await queue.read { db in
            var lookups: [(String, StatementArguments)] = [
                (Self.conversationDraftSQL, ["scope", "noor@plan.example", "thread"])
            ]
            for account in [nil, "noor@plan.example"] {
                for cursor in [nil, MailOrderKey(group: 0, sortKey: 100, tie: 1)] {
                    lookups.append(Self.savedDraftPage(scope: "scope", account: account, before: cursor, limit: 25))
                }
            }
            return try lookups.map { query, arguments in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + query, arguments: arguments)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
    }
    func draftPage(scope: String, account: String?, outbox: Bool, before: MailOrderKey?, limit: Int) async throws -> [MailDraftRecord] {
        try await queue.read { db in
            if !outbox {
                let (sql, arguments) = Self.savedDraftPage(scope: scope, account: account, before: before, limit: limit)
                return try Data.fetchAll(db, sql: sql, arguments: arguments).map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
            }
            let states = "('held','sending','uncertain','failed')"
            var sql = "SELECT d.payload FROM draft_outbox d WHERE d.scope=? AND d.state IN " + states
            var arguments: [DatabaseValueConvertible] = [scope]
            if let account { sql += " AND d.account=?"; arguments.append(account) }
            sql += " AND d.local_id=(SELECT other.local_id FROM draft_outbox other WHERE other.scope=d.scope AND other.account=d.account AND other.conversation=d.conversation AND other.state IN " + states + " ORDER BY other.sort_key DESC,other.local_id DESC LIMIT 1)"
            if let before { sql += " AND (d.sort_key<? OR (d.sort_key=? AND d.tie<?))"; arguments += [before.sortKey, before.sortKey, before.tie] }
            sql += " ORDER BY d.sort_key DESC,d.tie DESC LIMIT ?"; arguments.append(min(201, max(1, limit)))
            return try Data.fetchAll(db, sql: sql, arguments: StatementArguments(arguments)).map { try JSONDecoder().decode(MailDraftRecord.self, from: $0) }
        }
    }
    func putDraftRecord(_ record: MailDraftRecord, expectedGeneration: Int?, requireNewReply: Bool = false) async throws -> Bool {
        var updated = record
        updated.generation = (expectedGeneration ?? -1) + 1
        let next = updated
        return try await queue.write { db in
            if let expectedGeneration {
                try db.execute(sql: "UPDATE draft_outbox SET remote_id=?,generation=?,payload=?,state=?,dirty=?,conversation=?,sort_key=?,tie=? WHERE scope=? AND local_id=? AND generation=?",
                    arguments: [next.remote?.id, next.generation, try JSONEncoder().encode(next), next.state.rawValue, next.needsDelivery, next.snapshot.conversation.thread, Int64(next.snapshot.editedAt.timeIntervalSince1970 * 1000), MailMessageImporter.tie(account: next.snapshot.account, thread: next.snapshot.id.raw), next.scope, next.snapshot.id.raw, expectedGeneration])
            } else {
                if requireNewReply, let anchor = next.snapshot.replyToMessage, next.snapshot.isReply,
                   try Bool.fetchOne(db, sql: Self.existingReply,
                     arguments: [next.scope, next.snapshot.account, next.snapshot.conversation.thread,
                                 anchor.message, next.snapshot.inReplyTo]) == true { return false }
                if next.awaitingFirstEdit == true, let anchor = next.snapshot.replyToMessage,
                   next.snapshot.isReply, try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM draft_outbox WHERE scope=? AND local_id=? AND state='editing')
                    """, arguments: [next.scope, MailOvernightDrafts.draftID(for: next.snapshot.conversation, anchor: anchor).raw]) == true {
                    return false
                }
                try Self.insertDraft(next, in: db)
            }
            return db.changesCount == 1
        }
    }

    private static func insertDraft(_ next: MailDraftRecord, in db: Database) throws {
        try db.execute(sql: """
            INSERT OR IGNORE INTO draft_outbox(scope,local_id,account,remote_id,generation,payload,state,dirty,conversation,sort_key,tie)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [next.scope, next.snapshot.id.raw, next.snapshot.account, next.remote?.id, next.generation,
                            try JSONEncoder().encode(next), next.state.rawValue, next.needsDelivery,
                            next.snapshot.conversation.thread, Int64(next.snapshot.editedAt.timeIntervalSince1970 * 1000),
                            MailMessageImporter.tie(account: next.snapshot.account, thread: next.snapshot.id.raw)])
    }

    func permitsOvernightDraft(scope: String, conversation: MailConversationID, anchor: String) async throws -> Bool {
        try await queue.read { try Self.permitsOvernightDraft(scope: scope, conversation: conversation, anchor: anchor, in: $0) }
    }

    private static func permitsOvernightDraft(scope: String, conversation: MailConversationID, anchor: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT NOT EXISTS(SELECT 1 FROM draft_outbox WHERE scope=? AND account=? AND conversation=?
                AND (state NOT IN ('sent','deleted') OR
                     json_extract(CAST(payload AS TEXT),'$.snapshot.replyToMessage.message')=?))
            """, arguments: [scope, conversation.account, conversation.thread, anchor]) == true
    }

    func insertOvernightDraft(_ value: MailDraftRecord, anchor: MailMessageID, stores: MailStores,
                              isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        let conversation = value.snapshot.conversation
        guard value.awaitingFirstEdit != true, value.needsDelivery, value.state == .editing,
              value.snapshot.account == conversation.account, anchor.account == conversation.account,
              value.snapshot.replyToMessage == anchor, value.snapshot.isReply, let rfc = value.snapshot.inReplyTo else { return false }
        return try await stores.index.write { index in
            guard try MailOvernightDrafts.latestInbound(conversation, rfcID: rfc, in: index) == anchor.message else { return false }
            return try self.queue.write { db in
                try Task.checkCancellation()
                guard isEnabled() else { return false }
                guard try Self.permitsOvernightDraft(scope: value.scope, conversation: conversation, anchor: anchor.message, in: db),
                      isEnabled() else { return false }
                try Self.insertDraft(value, in: db)
                return db.changesCount == 1
            }
        }
    }

    func insertOvernightOutcome(_ payload: Data, scope: String, conversation: MailConversationID, anchor: MailMessageID,
                                rfcID: String, stores: MailStores, isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard anchor.account == conversation.account, !payload.isEmpty else { return false }
        return try await stores.index.write { index in
            guard try MailOvernightDrafts.latestInbound(conversation, rfcID: rfcID, in: index) == anchor.message else { return false }
            return try self.queue.write { db in
                try Task.checkCancellation()
                guard isEnabled(), try Self.permitsOvernightDraft(scope: scope, conversation: conversation, anchor: anchor.message, in: db),
                      isEnabled() else { return false }
                try Self.putOvernightOutcome(payload, scope: scope, conversation: conversation, anchor: anchor.message, in: db)
                return true
            }
        }
    }

    func recordOvernightOutcome(_ payload: Data, scope: String, conversation: MailConversationID, anchor: String) async throws {
        try await queue.write { try Self.putOvernightOutcome(payload, scope: scope, conversation: conversation, anchor: anchor, in: $0) }
    }

    private static func putOvernightOutcome(_ payload: Data, scope: String, conversation: MailConversationID, anchor: String, in db: Database) throws {
        try db.execute(sql: """
            INSERT OR REPLACE INTO overnight_outcome(scope,account,conversation,anchor,payload) VALUES (?,?,?,?,?)
            """, arguments: [scope, conversation.account, conversation.thread, anchor, payload])
    }

    func overnightOutcome(scope: String, conversation: MailConversationID) async throws -> (anchor: String, payload: Data)? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT anchor,payload FROM overnight_outcome WHERE scope=? AND account=? AND conversation=?",
                             arguments: [scope, conversation.account, conversation.thread]).map { ($0["anchor"], $0["payload"]) }
        }
    }

    private static let reviewable = """
          CASE WHEN json_valid(CAST(o.payload AS TEXT))
                   THEN json_extract(CAST(o.payload AS TEXT),'$.kind') END IN ('questions','note')
          AND NOT EXISTS (
            SELECT 1 FROM draft_outbox d INDEXED BY draft_outbox_conversation
            WHERE d.scope=o.scope AND d.account=o.account AND d.conversation=o.conversation
              AND (d.state NOT IN ('sent','deleted') OR
                   json_extract(CAST(d.payload AS TEXT),'$.snapshot.replyToMessage.message')=o.anchor)
              AND NOT (d.state IN ('editing','deleted') AND coalesce(json_extract(CAST(d.payload AS TEXT),'$.awaitingFirstEdit'),0)=1)
          )
        """

    private static let reviewPageSQL = """
        SELECT o.conversation,o.anchor,o.payload FROM overnight_outcome o
        WHERE o.scope=? AND o.account=? AND o.conversation>? AND \(reviewable)
        ORDER BY o.conversation LIMIT ?
        """

    private static let reviewCurrentSQL = """
        SELECT 1 FROM overnight_outcome o
        WHERE o.scope=? AND o.account=? AND o.conversation=? AND o.anchor=? AND o.payload=? AND \(reviewable)
        """

    private static let clearOutcomeSQL = """
        DELETE FROM overnight_outcome WHERE scope=? AND account=? AND conversation=? AND anchor=? AND payload=?
        """

    func overnightReviewPage(scope: String, account: String, after: String, limit: Int) async throws -> [MailOvernightRecord] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: Self.reviewPageSQL, arguments: [scope, account, after, min(64, max(1, limit))]).map {
                MailOvernightRecord(scope: scope, conversation: .init(account: account, thread: $0["conversation"]),
                                    anchor: .init(account: account, message: $0["anchor"]), payload: $0["payload"])
            }
        }
    }

    func isCurrentOvernightReview(_ record: MailOvernightRecord) async throws -> Bool {
        try await queue.read { db in
            try Bool.fetchOne(db, sql: Self.reviewCurrentSQL, arguments: [record.scope, record.conversation.account,
                record.conversation.thread, record.anchor.message, record.payload]) == true
        }
    }

    func clearOvernightOutcome(scope: String, matching record: MailOvernightRecord) async throws -> Bool {
        guard scope == record.scope, record.anchor.account == record.conversation.account else { return false }
        return try await queue.write { db in
            try db.execute(sql: Self.clearOutcomeSQL, arguments: [scope, record.conversation.account,
                record.conversation.thread, record.anchor.message, record.payload])
            return db.changesCount == 1
        }
    }

    func explainOvernightReview() async throws -> [String] {
        try await queue.read { db in
            let queries: [(String, StatementArguments)] = [
                (Self.reviewPageSQL, ["scope", "noor@plan.example", "", 32]),
                (Self.reviewCurrentSQL, ["scope", "noor@plan.example", "thread", "message", Data()]),
                (Self.clearOutcomeSQL, ["scope", "noor@plan.example", "thread", "message", Data()])
            ]
            return try queries.map { sql, args in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: args)
                    .map { $0["detail"] as String }.joined(separator: "\n")
            }
        }
    }

    func checkpointIfDue() {
        checkpointLock.lock(); defer { checkpointLock.unlock() }
        checkpointer.afterPiece(on: queue)
    }
    func truncateCheckpoint() {
        checkpointLock.lock(); defer { checkpointLock.unlock() }
        checkpointer.truncate(on: queue)
    }

    func nextSequence() async throws -> Int64 {
        try await queue.read { try Self.nextSequence(in: $0) }
    }
    private static func nextSequence(in db: Database) throws -> Int64 {
        guard let text = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key='next_seq'"),
              let value = Int64(text), value > 0, value < Int64.max else { throw Failure.corruptSequence }
        return value
    }

    func record(_ change: MailChange, account: String, assertions: [Assertion], conversations: Int, at: Int64, sequence: Int64? = nil) async throws -> Int64 {
        guard !account.isEmpty, account == account.lowercased(),
              assertions.allSatisfy({ $0.account == account }) else { throw Failure.invalidGroup }
        return try await commit(change, groupAccount: account, assertions: assertions,
                                conversations: conversations, at: at, sequence: sequence)
    }

    func record(_ change: MailChange, assertions: [Assertion], conversations: Int, at: Int64, sequence: Int64? = nil) async throws -> Int64 {
        let accounts = Set(assertions.map(\.account))
        return try await commit(change, groupAccount: accounts.count == 1 ? accounts.first! : "",
                                assertions: assertions, conversations: conversations, at: at, sequence: sequence)
    }

    func recordInverse(of change: MailChange, assertions: [Assertion], conversations: Int, at: Int64, sequence: Int64) async throws -> Int64 {
        let accounts = Set(assertions.map(\.account))
        return try await commit(change, groupAccount: accounts.count == 1 ? accounts.first! : "",
                                assertions: assertions, conversations: conversations, at: at, sequence: sequence, isUndo: true)
    }

    private func commit(_ change: MailChange, groupAccount: String, assertions: [Assertion], conversations: Int, at: Int64, sequence: Int64?, isUndo: Bool = false) async throws -> Int64 {
        guard conversations > 0, !assertions.isEmpty,
              assertions.allSatisfy({ !$0.account.isEmpty && $0.account == $0.account.lowercased() && !$0.messageID.isEmpty && !$0.labelRef.isEmpty }) else { throw Failure.invalidGroup }
        let encoded = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        return try await queue.write { db in
            let next = try Self.nextSequence(in: db)
            let seq = sequence ?? next
            guard seq >= next, seq < Int64.max else { throw Failure.corruptSequence }
            try db.execute(sql: "UPDATE meta SET value=? WHERE key='next_seq'", arguments: [String(seq + 1)])
            try db.execute(sql: "INSERT INTO change_group(group_seq,account,change,conversations,created_at,is_undo) VALUES(?,?,?,?,?,?)", arguments: [seq, groupAccount, encoded, conversations, at, isUndo])
            var replaced = Set<Int64>()
            let previous = try db.cachedStatement(sql: "SELECT group_seq FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?")
            let upsert = try db.cachedStatement(sql: """
                INSERT INTO label_intent(account,gmail_msg_id,label_ref,want,seq,group_seq,origin,created_at)
                VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(account,gmail_msg_id,label_ref) DO UPDATE SET
                want=excluded.want,seq=excluded.seq,group_seq=excluded.group_seq,origin=excluded.origin,
                state=0,sent_seq=NULL,attempts=0,next_attempt_at=NULL,failure=NULL,created_at=excluded.created_at
                """)
            for value in assertions {
                let account = value.account
                if let old = try Int64.fetchOne(previous, arguments: [account, value.messageID, value.labelRef]) { replaced.insert(old) }
                try upsert.execute(arguments: [account, value.messageID, value.labelRef, value.want, seq, seq, value.origin.rawValue, at])
            }
            for old in replaced where old != seq { try Self.removeEmptyGroup(old, db: db) }
            return seq
        }
    }

    struct StagedAssertion: Sendable {
        let thread: String
        let assertion: Assertion
        let previous: Bool
    }

    func appendStage(_ stage: String, values: [StagedAssertion]) async throws {
        guard !stage.isEmpty, !values.isEmpty, values.count <= 500,
              values.allSatisfy({ !$0.thread.isEmpty && !$0.assertion.account.isEmpty &&
                  $0.assertion.account == $0.assertion.account.lowercased() &&
                  !$0.assertion.messageID.isEmpty && !$0.assertion.labelRef.isEmpty }) else { throw Failure.invalidGroup }
        try await queue.write { db in
            for value in values {
                let item = value.assertion
                try db.execute(sql: """
                    INSERT INTO action_stage(stage,account,thread,gmail_msg_id,label_ref,want,previous,origin)
                    VALUES(?,?,?,?,?,?,?,?)
                    """, arguments: [stage, item.account, value.thread, item.messageID, item.labelRef,
                        item.want, value.previous, item.origin.rawValue])
            }
        }
    }

    func discardUncommittedStages() async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM action_stage")
            try db.execute(sql: "DELETE FROM removal_review_item WHERE review IN (SELECT id FROM removal_review WHERE state=0)")
            try db.execute(sql: "DELETE FROM removal_review WHERE state=0")
        }
    }

    func discardStage(_ stage: String) async throws {
        try await queue.write { try $0.execute(sql: "DELETE FROM action_stage WHERE stage=?", arguments: [stage]) }
    }

    func commitStage(_ stage: String, change: MailChange, sequence: Int64, at: Int64) async throws -> Int {
        let encoded = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        return try await queue.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM (SELECT account,thread FROM action_stage WHERE stage=? GROUP BY account,thread)", arguments: [stage]) ?? 0
            guard count > 0 else { return 0 }
            let next = try Self.nextSequence(in: db)
            guard sequence >= next, sequence < Int64.max else { throw Failure.corruptSequence }
            let account = try String.fetchOne(db, sql: "SELECT CASE WHEN count(DISTINCT account)=1 THEN min(account) ELSE '' END FROM action_stage WHERE stage=?", arguments: [stage]) ?? ""
            try db.execute(sql: "UPDATE meta SET value=? WHERE key='next_seq'", arguments: [String(sequence + 1)])
            try db.execute(sql: "INSERT INTO change_group(group_seq,account,change,conversations,created_at,is_undo) VALUES(?,?,?,?,?,0)", arguments: [sequence, account, encoded, count, at])
            try db.execute(sql: """
                UPDATE action_stage SET replaced=(SELECT group_seq FROM label_intent i
                    WHERE i.account=action_stage.account AND i.gmail_msg_id=action_stage.gmail_msg_id AND i.label_ref=action_stage.label_ref)
                WHERE stage=?;
                """, arguments: [stage])
            try db.execute(sql: """
                INSERT INTO label_intent(account,gmail_msg_id,label_ref,want,seq,group_seq,origin,created_at)
                SELECT account,gmail_msg_id,label_ref,want,?,?,origin,? FROM action_stage WHERE stage=?
                ON CONFLICT(account,gmail_msg_id,label_ref) DO UPDATE SET
                want=excluded.want,seq=excluded.seq,group_seq=excluded.group_seq,origin=excluded.origin,
                state=0,sent_seq=NULL,attempts=0,next_attempt_at=NULL,failure=NULL,created_at=excluded.created_at;
                """, arguments: [sequence, sequence, at, stage])
            try db.execute(sql: """
                INSERT INTO action_inverse(group_seq,account,thread,gmail_msg_id,label_ref,want)
                SELECT ?,account,thread,gmail_msg_id,label_ref,previous FROM action_stage WHERE stage=?;
                DELETE FROM change_group WHERE group_seq IN (SELECT replaced FROM action_stage WHERE stage=?)
                    AND NOT EXISTS(SELECT 1 FROM label_intent WHERE label_intent.group_seq=change_group.group_seq);
                DELETE FROM action_stage WHERE stage=?;
                DELETE FROM action_inverse WHERE group_seq NOT IN
                    (SELECT DISTINCT group_seq FROM action_inverse ORDER BY group_seq DESC LIMIT 50);
                """, arguments: [sequence, stage, stage, stage])
            return count
        }
    }

    func commitStoredInverse(_ group: Int64, change: MailChange, sequence: Int64, at: Int64) async throws -> Int {
        let encoded = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        return try await queue.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM (SELECT account,thread FROM action_inverse WHERE group_seq=? GROUP BY account,thread)", arguments: [group]) ?? 0
            guard count > 0 else { throw Failure.invalidGroup }
            let next = try Self.nextSequence(in: db)
            guard sequence >= next, sequence < Int64.max else { throw Failure.corruptSequence }
            let account = try String.fetchOne(db, sql: "SELECT CASE WHEN count(DISTINCT account)=1 THEN min(account) ELSE '' END FROM action_inverse WHERE group_seq=?", arguments: [group]) ?? ""
            try db.execute(sql: "UPDATE meta SET value=? WHERE key='next_seq'", arguments: [String(sequence + 1)])
            try db.execute(sql: "INSERT INTO change_group(group_seq,account,change,conversations,created_at,is_undo) VALUES(?,?,?,?,?,1)", arguments: [sequence, account, encoded, count, at])
            try db.execute(sql: """
                UPDATE action_inverse SET replaced=(SELECT i.group_seq FROM label_intent i
                    WHERE i.account=action_inverse.account AND i.gmail_msg_id=action_inverse.gmail_msg_id AND i.label_ref=action_inverse.label_ref)
                WHERE group_seq=?;
                INSERT INTO label_intent(account,gmail_msg_id,label_ref,want,seq,group_seq,origin,created_at)
                SELECT account,gmail_msg_id,label_ref,want,?,?,0,? FROM action_inverse WHERE group_seq=?
                ON CONFLICT(account,gmail_msg_id,label_ref) DO UPDATE SET
                want=excluded.want,seq=excluded.seq,group_seq=excluded.group_seq,origin=excluded.origin,
                state=0,sent_seq=NULL,attempts=0,next_attempt_at=NULL,failure=NULL,created_at=excluded.created_at;
                DELETE FROM change_group WHERE group_seq IN (SELECT replaced FROM action_inverse WHERE group_seq=?)
                    AND NOT EXISTS(SELECT 1 FROM label_intent WHERE label_intent.group_seq=change_group.group_seq);
                DELETE FROM action_inverse WHERE group_seq=?;
                """, arguments: [group, sequence, sequence, at, group, group, group])
            return count
        }
    }

    struct Cursor: Sendable {
        let sequence: Int64
        let account: String
        let message: String
        let label: String
        init(_ assertion: StoredAssertion) {
            sequence = assertion.seq; account = assertion.assertion.account
            message = assertion.assertion.messageID; label = assertion.assertion.labelRef
        }
    }

    func assertions(after cursor: Cursor? = nil, limit: Int = 500) async throws -> [StoredAssertion] {
        guard (1...500).contains(limit) else { throw Failure.invalidGroup }
        return try await queue.read { db in
            let predicate = cursor == nil ? "" : "WHERE (seq,account,gmail_msg_id,label_ref) > (?,?,?,?)"
            var arguments = StatementArguments()
            if let cursor { arguments += [cursor.sequence, cursor.account, cursor.message, cursor.label] }
            arguments += [limit]
            return try Row.fetchAll(db, sql: "SELECT * FROM label_intent \(predicate) ORDER BY seq,account,gmail_msg_id,label_ref LIMIT ?", arguments: arguments).map(Self.decode)
        }
    }

    func assertions(account: String, messages: [String]) async throws -> [StoredAssertion] {
        guard !messages.isEmpty, messages.count <= 100 else { throw Failure.invalidGroup }
        return try await queue.read { db in
            let slots = Array(repeating: "?", count: messages.count).joined(separator: ",")
            return try Row.fetchAll(db, sql: "SELECT * FROM label_intent WHERE account=? AND gmail_msg_id IN (\(slots)) ORDER BY gmail_msg_id,label_ref", arguments: StatementArguments([account] + messages)).map(Self.decode)
        }
    }

    func nextAttempt(account: String) async throws -> Int64? {
        try await queue.read {
            try Int64.fetchOne($0, sql: "SELECT min(coalesce(next_attempt_at,0)) FROM label_intent WHERE account=? AND state=0", arguments: [account])
        }
    }

    func assertions(group: Int64, after cursor: Cursor? = nil) async throws -> [StoredAssertion] {
        try await queue.read { db in
            var arguments: StatementArguments = [group]
            let after: String
            if let cursor {
                after = " AND (account,gmail_msg_id,label_ref) > (?,?,?)"
                arguments += [cursor.account, cursor.message, cursor.label]
            } else { after = "" }
            return try Row.fetchAll(db, sql: "SELECT * FROM label_intent WHERE group_seq=?\(after) ORDER BY account,gmail_msg_id,label_ref LIMIT 500", arguments: arguments).map(Self.decode)
        }
    }

    func refused(after sequence: Int64 = 0, limit: Int = 51) async throws -> [MailRefusedChange] {
        guard sequence >= 0, (1...100).contains(limit) else { throw Failure.invalidGroup }
        return try await queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT g.*, (SELECT failure FROM label_intent i WHERE i.group_seq=g.group_seq AND i.state=3 ORDER BY account,gmail_msg_id,label_ref LIMIT 1) AS refusal
                FROM change_group g WHERE group_seq>? AND EXISTS(SELECT 1 FROM label_intent i WHERE i.group_seq=g.group_seq AND i.state=3)
                ORDER BY group_seq LIMIT ?
                """, arguments: [sequence, limit]).map { row in
                    let seq: Int64 = row["group_seq"], count: Int = row["conversations"]
                    let encoded: String = row["change"], code: String = row["refusal"]
                    guard seq > 0, let failure = MailFailure(rawValue: code) else { throw Failure.invalidGroup }
                    return MailRefusedChange(receipt: MailReceipt(sequence: UInt64(seq), count: count),
                        change: try JSONDecoder().decode(MailChange.self, from: Data(encoded.utf8)), count: count,
                        failure: failure, account: row["account"], isUndo: row["is_undo"])
                }
        }
    }

    func hasPending(account: String, at: Int64) async throws -> Bool {
        try await queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM label_intent WHERE account=? AND state=0 AND (next_attempt_at IS NULL OR next_attempt_at<=?))", arguments: [account, at]) ?? false
        }
    }

    func claim(account: String, at: Int64) async throws -> [StoredAssertion] {
        try await queue.write { db in
            guard let message = try String.fetchOne(db, sql: """
                SELECT gmail_msg_id FROM label_intent WHERE account=? AND state=0
                AND (next_attempt_at IS NULL OR next_attempt_at<=?) ORDER BY seq,gmail_msg_id LIMIT 1
                """, arguments: [account, at]) else { return [] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM label_intent WHERE account=? AND gmail_msg_id=? AND state=0
                AND (next_attempt_at IS NULL OR next_attempt_at<=?) ORDER BY seq,label_ref LIMIT 100
                """, arguments: [account, message, at]).map(Self.decode)
            for row in rows {
                try db.execute(sql: "UPDATE label_intent SET state=1,sent_seq=seq,attempts=attempts+1 WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND state=0",
                    arguments: [account, message, row.assertion.labelRef, row.seq])
            }
            return rows.map { var row = $0; row.state = .inFlight; row.sentSeq = row.seq; row.attempts += 1; return row }
        }
    }

    func reschedule(_ keys: [SentKey], at: Int64) async throws {
        try await queue.write { db in
            for key in keys {
                try db.execute(sql: """
                    UPDATE label_intent SET state=0,sent_seq=NULL,next_attempt_at=?
                    WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND sent_seq=?
                    """, arguments: [at, key.account, key.messageID, key.labelRef, key.sentSeq, key.sentSeq])
            }
        }
    }

    func markInFlight(_ keys: [SentKey]) async throws {
        try await queue.write { db in
            for key in keys {
                try db.execute(sql: """
                    UPDATE label_intent SET state=1,sent_seq=seq,attempts=attempts+1
                    WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND state=0
                    """, arguments: [key.account, key.messageID, key.labelRef, key.sentSeq])
            }
        }
    }

    func confirmed(_ keys: [SentKey]) async throws {
        try await queue.write { db in
            for key in keys {
                let arguments: StatementArguments = [key.account, key.messageID, key.labelRef, key.sentSeq, key.sentSeq]
                let group = try Int64.fetchOne(db, sql: "SELECT group_seq FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND sent_seq=?", arguments: arguments)
                try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND sent_seq=?", arguments: arguments)
                if let group { try Self.removeEmptyGroup(group, db: db) }
            }
        }
    }

    func discardForVerifiedRemoval(account: String, messages: [String]) async throws {
        guard MailAddressRules.isValid(account), account == account.lowercased(),
              (1...100).contains(messages.count), messages.allSatisfy({ !$0.isEmpty }) else {
            throw Failure.invalidGroup
        }
        try await queue.write { db in
            var groups = Set<Int64>()
            for message in Set(messages) {
                groups.formUnion(try Int64.fetchAll(db, sql: "SELECT DISTINCT group_seq FROM label_intent WHERE account=? AND gmail_msg_id=?", arguments: [account, message]))
                try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND gmail_msg_id=?", arguments: [account, message])
                try db.execute(sql: "DELETE FROM action_inverse WHERE account=? AND gmail_msg_id=?", arguments: [account, message])
            }
            for group in groups { try Self.removeEmptyGroup(group, db: db) }
        }
    }

    func refused(_ keys: [SentKey], failure: MailFailure) async throws {
        try await queue.write { db in
            for key in keys {
                try db.execute(sql: "UPDATE label_intent SET state=3,failure=? WHERE account=? AND gmail_msg_id=? AND label_ref=? AND seq=? AND sent_seq=?",
                    arguments: [failure.rawValue, key.account, key.messageID, key.labelRef, key.sentSeq, key.sentSeq])
            }
        }
    }

    func retry(group: Int64) async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE label_intent SET state=0,sent_seq=NULL,failure=NULL,next_attempt_at=NULL WHERE group_seq=? AND state=3", arguments: [group])
        }
    }

    func namedLabelRefs(account: String) async throws -> [String] {
        try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT label_ref FROM label_intent WHERE account=? AND state=0 AND label_ref LIKE 'name:%' ORDER BY label_ref", arguments: [account])
        }
    }

    func rewriteLabelRef(account: String, from: String, to: String) async throws -> [String] {
        guard from.hasPrefix("name:"), !to.isEmpty, !to.hasPrefix("name:") else { throw Failure.invalidGroup }
        return try await queue.write { db in
            let messages = try String.fetchAll(db, sql: "SELECT gmail_msg_id FROM label_intent WHERE account=? AND label_ref=? ORDER BY gmail_msg_id", arguments: [account, from])
            var groups = Set<Int64>()
            for message in messages {
                let named = try Row.fetchOne(db, sql: "SELECT seq,group_seq FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [account, message, from])!
                let namedSeq: Int64 = named["seq"], namedGroup: Int64 = named["group_seq"]
                if let existing = try Row.fetchOne(db, sql: "SELECT seq,group_seq FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [account, message, to]) {
                    let existingSeq: Int64 = existing["seq"], existingGroup: Int64 = existing["group_seq"]
                    if existingSeq > namedSeq {
                        try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [account, message, from])
                        groups.insert(namedGroup); continue
                    }
                    if try Bool.fetchOne(db, sql: "SELECT state<>0 FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [account, message, to]) == true { continue }
                    try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [account, message, to])
                    groups.insert(existingGroup)
                }
                try db.execute(sql: "UPDATE label_intent SET label_ref=? WHERE account=? AND gmail_msg_id=? AND label_ref=?", arguments: [to, account, message, from])
            }
            for table in ["action_inverse", "action_stage"] {
                try db.execute(sql: "UPDATE OR IGNORE \(table) SET label_ref=? WHERE account=? AND label_ref=?", arguments: [to, account, from])
                try db.execute(sql: "DELETE FROM \(table) WHERE account=? AND label_ref=?", arguments: [account, from])
            }
            for group in groups { try Self.removeEmptyGroup(group, db: db) }
            return messages
        }
    }

    func discardNamedRemovals(account: String, ref: String) async throws -> (messages: [String], remaining: Bool) {
        try await queue.write { db in
            let messages = try String.fetchAll(db, sql: "SELECT gmail_msg_id FROM label_intent WHERE account=? AND label_ref=? AND want=0 AND state=0 ORDER BY gmail_msg_id", arguments: [account, ref])
            let groups = try Int64.fetchAll(db, sql: "SELECT DISTINCT group_seq FROM label_intent WHERE account=? AND label_ref=? AND want=0 AND state=0", arguments: [account, ref])
            try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND label_ref=? AND want=0 AND state=0", arguments: [account, ref])
            for group in groups { try Self.removeEmptyGroup(group, db: db) }
            let remaining = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM label_intent WHERE account=? AND label_ref=? AND state=0)", arguments: [account, ref]) ?? false
            return (messages, remaining)
        }
    }

    func refuseNamed(account: String, ref: String, failure: MailFailure) async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE label_intent SET state=3,failure=?,sent_seq=seq WHERE account=? AND label_ref=? AND state=0",
                           arguments: [failure.rawValue, account, ref])
        }
    }

    func discardUndeliveredRuleAssertions(account: String) async throws -> [String] {
        try await queue.write { db in
            let messages = try String.fetchAll(db, sql: "SELECT DISTINCT gmail_msg_id FROM label_intent WHERE account=? AND origin=1 AND state=0 ORDER BY gmail_msg_id", arguments: [account])
            guard !messages.isEmpty else { return [] }
            let groups = try Int64.fetchAll(db, sql: "SELECT DISTINCT group_seq FROM label_intent WHERE account=? AND origin=1 AND state=0", arguments: [account])
            try db.execute(sql: "DELETE FROM label_intent WHERE account=? AND origin=1 AND state=0", arguments: [account])
            for group in groups { try Self.removeEmptyGroup(group, db: db) }
            return messages
        }
    }

    func recoverInterruptedDelivery() async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE label_intent SET state=0,sent_seq=NULL WHERE state IN (1,2)")
        }
    }

    private static func removeEmptyGroup(_ sequence: Int64, db: Database) throws {
        try db.execute(sql: "DELETE FROM change_group WHERE group_seq=? AND NOT EXISTS(SELECT 1 FROM label_intent WHERE group_seq=?)", arguments: [sequence, sequence])
    }
    private static func decode(_ row: Row) throws -> StoredAssertion {
        guard let origin = AssertionOrigin(rawValue: row["origin"]), let state = AssertionState(rawValue: row["state"]) else { throw Failure.invalidGroup }
        let failure: String? = row["failure"]
        return StoredAssertion(assertion: Assertion(account: row["account"], messageID: row["gmail_msg_id"], labelRef: row["label_ref"], want: row["want"], origin: origin),
            seq: row["seq"], sentSeq: row["sent_seq"], groupSeq: row["group_seq"], state: state,
            attempts: row["attempts"], nextAttemptAt: row["next_attempt_at"], failure: failure.flatMap(MailFailure.init(rawValue:)), createdAt: row["created_at"])
    }

    func beginRemovalReview(_ id: String, account: String, at: Int64) async throws {
        guard !id.isEmpty, MailAddressRules.isValid(account), account == account.lowercased(), at >= 0 else { throw Failure.invalidGroup }
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO removal_review(id,account,created_at) VALUES(?,?,?)", arguments: [id, account, at])
        }
    }
    func appendRemovalReview(_ id: String, messages: [String]) async throws {
        guard (1...100).contains(messages.count), messages.allSatisfy({ !$0.isEmpty }) else { throw Failure.invalidGroup }
        try await queue.write { db in
            guard try Int.fetchOne(db, sql: "SELECT state FROM removal_review WHERE id=?", arguments: [id]) == 0 else { throw Failure.invalidGroup }
            for message in messages {
                try db.execute(sql: "INSERT OR IGNORE INTO removal_review_item(review,gmail_id) VALUES(?,?)", arguments: [id, message])
            }
        }
    }
    func removalReview(_ id: String) async throws -> MailRemovalReview? {
        try await queue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id,account,choice,CASE WHEN state=1 THEN total ELSE
                    (SELECT count(*) FROM removal_review_item WHERE review=id) END AS total
                FROM removal_review WHERE id=?
                """, arguments: [id]) else { return nil }
            let raw: String? = row[2]
            return MailRemovalReview(id: row[0], account: row[1], count: row[3], choice: raw.flatMap(MailChoice.init(rawValue:)))
        }
    }
    func removalReviewMessages(_ id: String, after: String?, limit: Int = 50) async throws -> [String] {
        guard (1...100).contains(limit) else { throw Failure.invalidGroup }
        return try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT gmail_id FROM removal_review_item WHERE review=? AND gmail_id>? ORDER BY gmail_id LIMIT ?",
                arguments: [id, after ?? "", limit])
        }
    }
    func commitRemovalReview(_ id: String, choice: MailChoice) async throws {
        guard choice == .remove || choice == .keepHere else { throw Failure.invalidGroup }
        try await queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT state,choice FROM removal_review WHERE id=?", arguments: [id]) else { throw Failure.invalidGroup }
            let state: Int = row[0], existing: String? = row[1]
            if state == 1 {
                guard existing == choice.rawValue else { throw Failure.invalidGroup }
                return
            }
            let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM removal_review_item WHERE review=?", arguments: [id])!
            guard count > 0 else { throw Failure.invalidGroup }
            try db.execute(sql: "UPDATE removal_review SET state=1,choice=?,total=? WHERE id=?", arguments: [choice.rawValue, count, id])
        }
    }
    func pendingRemovalReviews() async throws -> [String] {
        try await queue.read { try String.fetchAll($0, sql: "SELECT id FROM removal_review WHERE state=1 ORDER BY created_at,id") }
    }
    func finishRemovalReviewMessages(_ id: String, messages: [String]) async throws {
        guard (1...100).contains(messages.count) else { throw Failure.invalidGroup }
        try await queue.write { db in
            guard try Int.fetchOne(db, sql: "SELECT state FROM removal_review WHERE id=?", arguments: [id]) == 1 else { throw Failure.invalidGroup }
            for message in messages {
                try db.execute(sql: "DELETE FROM removal_review_item WHERE review=? AND gmail_id=?", arguments: [id, message])
            }
            try db.execute(sql: "DELETE FROM removal_review WHERE id=? AND NOT EXISTS(SELECT 1 FROM removal_review_item WHERE review=?)", arguments: [id, id])
        }
    }
    func discardRemovalReview(_ id: String) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM removal_review_item WHERE review=? AND EXISTS(SELECT 1 FROM removal_review WHERE id=? AND state=0)", arguments: [id, id])
            try db.execute(sql: "DELETE FROM removal_review WHERE id=? AND state=0", arguments: [id])
        }
    }
}

#endif
