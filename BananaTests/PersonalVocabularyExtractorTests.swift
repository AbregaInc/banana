#if BANANA_FEATURE_VOICE
import FluidAudio
import GRDB
import XCTest

final class PersonalVocabularyExtractorTests: XCTestCase {
    func testSQLiteQueriesUseIndexSearchWithoutScanOrTempBTree() throws {
        let mailDB = try DatabaseQueue()
        try mailDB.write { db in
            try db.execute(sql: MailIndexSchema.schema)
            try db.execute(sql: "INSERT INTO account(account_pk, email) VALUES(1, 'noor@plan.example')")
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES(1, 1, 'SENT', 'SENT', 0)")
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES(2, 1, 'INBOX', 'INBOX', 0)")
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyMailReader.accountsSQL, arguments: [8], label: "mail.accountsSQL")
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyMailReader.labelsSQL, arguments: [1], label: "mail.labelsSQL")
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyMailReader.recentLabelMessagesSQL, arguments: [1, 400], label: "mail.recentLabelMessagesSQL")
        }

        let waDB = try DatabaseQueue()
        try waDB.write { db in
            try db.execute(sql: """
                CREATE TABLE chats(jid TEXT PRIMARY KEY, kind TEXT, name TEXT, archived INTEGER, last_message_ts INTEGER);
                CREATE TABLE messages(
                    rowid INTEGER PRIMARY KEY AUTOINCREMENT,
                    chat_jid TEXT,
                    msg_id TEXT,
                    ts INTEGER,
                    from_me INTEGER,
                    sender_name TEXT,
                    text TEXT,
                    display_text TEXT,
                    media_caption TEXT,
                    revoked INTEGER DEFAULT 0,
                    deleted_for_me INTEGER DEFAULT 0,
                    deleted_at INTEGER,
                    payload_purged_at INTEGER,
                    banana_payload_kind TEXT,
                    is_forwarded INTEGER DEFAULT 0,
                    UNIQUE(chat_jid, msg_id)
                );
                CREATE TABLE history_classification(
                    chat TEXT NOT NULL,
                    id TEXT NOT NULL,
                    source TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    PRIMARY KEY(chat, id, source)
                ) WITHOUT ROWID;
                """)
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyWhatsAppReader.recentMessagesSQL, arguments: [1500], label: "whatsapp.recentMessagesSQL")
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyWhatsAppReader.restrictionCheckSQL, arguments: ["1@g.us", "msg-1"], label: "whatsapp.restrictionCheckSQL")
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VocabNotesPlan-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let notesURL = root.appendingPathComponent("notes.sqlite")
        _ = try NoteRepository(url: notesURL, legacyURL: root.appendingPathComponent("notes.json"))
        let notesDB = try DatabaseQueue(path: notesURL.path)
        try notesDB.read { db in
            try assertSearchOnlyPlan(db, sql: PersonalVocabularyNotesReader.recentNotesSQL, arguments: [100], label: "notes.recentNotesSQL")
        }
    }

    func testExtractorWeightsAuthoredRecencyDiversityAndFiltersNoise() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let staleMs = Int64(now.addingTimeInterval(-180 * 86_400).timeIntervalSince1970 * 1_000)

        let docs = [
            VocabularySourceDocument(
                id: "mail:1",
                source: "mail",
                timestampMs: nowMs - 86_400_000,
                fromMe: true,
                text: """
                Let's align on VeloxGrid OKRs, Parakeet, and CoreML latency for Project Horizon with Noor Haddad.
                Ignore https://veloxgrid.example/path?a=1, noor@veloxgrid.example, 550e8400-e29b-41d4-a716-446655440000, and deadbeefcafebabe.
                > On Monday someone wrote LegacyQuirk and StaleWidget
                """,
                namedPeople: ["Noor Haddad"],
                domains: ["veloxgrid.example"],
                contactKeys: ["noor@veloxgrid.example", "veloxgrid.example", "noor", "haddad"]
            ),
            VocabularySourceDocument(
                id: "whatsapp:chat1",
                source: "whatsapp",
                timestampMs: nowMs - 3_600_000,
                fromMe: true,
                text: "Noor Haddad confirmed Parakeet and CoreML benchmarks passed for Project Horizon KPI targets with kresteldb.",
                namedPeople: ["Noor Haddad"],
                domains: [],
                contactKeys: ["noor haddad", "noor", "haddad"]
            ),
            VocabularySourceDocument(
                id: "notes:1",
                source: "notes",
                timestampMs: nowMs - 7_200_000,
                fromMe: true,
                text: "Reviewed kresteldb shards and ARR plan for HeliosBio with Tarek Mansour.",
                namedPeople: ["Tarek Mansour"],
                domains: [],
                contactKeys: ["tarek mansour", "tarek"]
            ),
            VocabularySourceDocument(
                id: "mail:2",
                source: "mail",
                timestampMs: staleMs,
                fromMe: false,
                text: "Stale InboundVendor only mentioned once long ago plus uniqueoneword.",
                namedPeople: ["Old Contact"],
                domains: [],
                contactKeys: ["old@vendor.example"]
            ),
        ]

        let commonWords: Set<String> = ["target", "targets", "plan", "today", "latency", "shards", "ignore"]
        let snapshot = PersonalVocabularyExtractor.extract(from: docs, now: now, maxEntries: 50) {
            commonWords.contains($0)
        }

        let terms = snapshot.entries.map(\.term)
        XCTAssertTrue(terms.contains("Noor Haddad"))
        XCTAssertTrue(terms.contains("CoreML"))
        XCTAssertTrue(terms.contains("Parakeet"))
        XCTAssertTrue(terms.contains("ARR"))
        XCTAssertTrue(terms.contains("KPI"))
        XCTAssertTrue(terms.contains("Project Horizon"))
        XCTAssertTrue(terms.contains("kresteldb"))
        XCTAssertTrue(terms.contains(where: { $0.caseInsensitiveCompare("VeloxGrid") == .orderedSame }))
        XCTAssertFalse(terms.contains("uniqueoneword"))
        XCTAssertFalse(terms.contains(where: { $0.contains("https") || $0.contains("@") || $0.contains("550e8400") || $0.contains("deadbeef") }))
        XCTAssertFalse(terms.contains("LegacyQuirk"))
        XCTAssertFalse(terms.contains("StaleWidget"))

        if let recentIdx = terms.firstIndex(of: "Noor Haddad"),
           let oldIdx = terms.firstIndex(of: "Old Contact") {
            XCTAssertLessThan(recentIdx, oldIdx)
        } else {
            XCTFail("Expected both recent and old contacts in ranked entries")
        }
    }

    func testMailWhatsAppAndNotesReadersRespectExclusions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VocabReaders-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let mailRoot = root.appendingPathComponent("Mail")
        let dirs = try await Task.detached { try MailDirectories(root: mailRoot) }.value
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        let indexDB = try DatabaseQueue(path: dirs.indexDatabase.path)
        try await indexDB.write { db in
            try db.execute(sql: MailIndexSchema.schema)
            try db.execute(sql: "INSERT INTO account(account_pk, email) VALUES(1, 'noor@plan.example')")
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES(1, 1, 'SENT', 'SENT', 0)")
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES(2, 1, 'INBOX', 'INBOX', 0)")

            try db.execute(sql: """
                INSERT INTO message(msg_pk, account_pk, gmail_id, thread_pk, internal_date, fetch_state, flags, vis, from_addr, from_name, subject, snippet, recipients, list_id)
                VALUES(1, 1, 'g-sent', 10, ?, 2, ?, 0, 'noor@plan.example', 'Noor Haddad', 'VeloxGrid Sync', 'Check GRDB migration', '{"to":["keiko@veloxgrid.example"],"cc":[],"bcc":[]}', NULL)
                """, arguments: [nowMs, MailMessageFlags.fromMe.rawValue])
            try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES(1, 1)")

            try db.execute(sql: """
                INSERT INTO message(msg_pk, account_pk, gmail_id, thread_pk, internal_date, fetch_state, flags, vis, from_addr, from_name, subject, snippet, recipients, list_id)
                VALUES(2, 1, 'g-list', 11, ?, 2, 0, 0, 'digest@news.example', 'Digest', 'NewsletterNoise', 'UnsubscribePromo', '{"to":[],"cc":[],"bcc":[]}', '<list.news.example>')
                """, arguments: [nowMs])
            try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES(2, 2)")

            try db.execute(sql: """
                INSERT INTO message(msg_pk, account_pk, gmail_id, thread_pk, internal_date, fetch_state, flags, vis, from_addr, from_name, subject, snippet, recipients, list_id)
                VALUES(3, 1, 'g-spam', 12, ?, 2, 0, 2, 'spam@bad.example', 'Spammer', 'SpamKeyword', 'SpamSnippet', '{"to":[],"cc":[],"bcc":[]}', NULL)
                """, arguments: [nowMs])
            try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES(3, 2)")
        }

        let prepared = MailPreparedBody(
            version: 1,
            text: MailText(blocks: [
                MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "Prepared AuthoredPhrase QwenBenchToken.")]),
                MailTextBlock(kind: .quote(depth: 1), runs: [MailTextRun(text: "QuotedNoiseToken")]),
            ]),
            shownAsText: false,
            quoteStartsAt: 1,
            prefersOriginal: false
        )
        let encodedPrepared = try MailBlobCodec.encode(try JSONEncoder().encode(prepared))
        let blobsDB = try DatabaseQueue(path: dirs.blobsDatabase.path)
        var blobMigrator = DatabaseMigrator()
        MailBlobSchema.register(in: &blobMigrator)
        try blobMigrator.migrate(blobsDB)
        try await blobsDB.write { db in
            try db.execute(
                sql: "INSERT INTO content(account, gmail_id, thread_id, internal_date, fts_rowid, headers, structure, level, bytes, stored_at, content_rev) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                arguments: ["noor@plan.example", "g-sent", "t-10", nowMs, 1, Data(), Data(), 2, 0, nowMs, 1]
            )
            try db.execute(
                sql: "INSERT INTO prepared(account, gmail_id, prep_version, body, text, bytes, made_at, source_rev) VALUES(?,?,?,?,?,?,?,?)",
                arguments: ["noor@plan.example", "g-sent", 1, encodedPrepared, Data(), encodedPrepared.count, nowMs, 1]
            )
        }

        let mailDocs = PersonalVocabularyMailReader.loadDocuments(directories: dirs)
        XCTAssertEqual(mailDocs.count, 1)
        XCTAssertTrue(mailDocs[0].text.contains("Prepared AuthoredPhrase QwenBenchToken"))
        XCTAssertFalse(mailDocs[0].text.contains("QuotedNoiseToken"))

        let waRoot = root.appendingPathComponent("WhatsApp")
        let waAccount = waRoot.appendingPathComponent("acc1")
        try FileManager.default.createDirectory(at: waAccount, withIntermediateDirectories: true)
        let waDB = try DatabaseQueue(path: waAccount.appendingPathComponent("wacli.db").path)
        try await waDB.write { db in
            try db.execute(sql: """
                CREATE TABLE chats(jid TEXT PRIMARY KEY, kind TEXT, name TEXT, archived INTEGER, last_message_ts INTEGER);
                CREATE TABLE messages(
                    rowid INTEGER PRIMARY KEY AUTOINCREMENT,
                    chat_jid TEXT,
                    msg_id TEXT,
                    ts INTEGER,
                    from_me INTEGER,
                    sender_name TEXT,
                    text TEXT,
                    display_text TEXT,
                    media_caption TEXT,
                    revoked INTEGER DEFAULT 0,
                    deleted_for_me INTEGER DEFAULT 0,
                    deleted_at INTEGER,
                    payload_purged_at INTEGER,
                    banana_payload_kind TEXT,
                    is_forwarded INTEGER DEFAULT 0,
                    UNIQUE(chat_jid, msg_id)
                );
                INSERT INTO chats VALUES('noor@s.whatsapp.net', 'dm', 'Noor Haddad', 0, 1780000000);
                INSERT INTO chats VALUES('arch@g.us', 'group', 'ArchivedChat', 1, 1780000000);
                INSERT INTO messages(chat_jid, msg_id, ts, from_me, sender_name, text, revoked, deleted_for_me, banana_payload_kind, is_forwarded)
                VALUES('noor@s.whatsapp.net', 'm-ok', 1780000000, 1, 'Me', 'Let us test HeliosBio telemetry.', 0, 0, '', 0);
                INSERT INTO messages(chat_jid, msg_id, ts, from_me, sender_name, text, revoked, deleted_for_me, banana_payload_kind, is_forwarded)
                VALUES('noor@s.whatsapp.net', 'm-revoked', 1780000001000, 0, 'Noor', 'RevokedSecret', 1, 0, '', 0);
                INSERT INTO messages(chat_jid, msg_id, ts, from_me, sender_name, text, revoked, deleted_for_me, banana_payload_kind, is_forwarded)
                VALUES('noor@s.whatsapp.net', 'm-fwd', 1780000002000, 0, 'Noor', 'ForwardedNoise', 0, 0, '', 1);
                INSERT INTO messages(chat_jid, msg_id, ts, from_me, sender_name, text, revoked, deleted_for_me, banana_payload_kind, is_forwarded)
                VALUES('noor@s.whatsapp.net', 'm-restricted', 1780000003000, 0, 'Noor', 'RestrictedSecret', 0, 0, '', 0);
                INSERT INTO messages(chat_jid, msg_id, ts, from_me, sender_name, text, revoked, deleted_for_me, banana_payload_kind, is_forwarded)
                VALUES('arch@g.us', 'm-arch', 1780000004000, 0, 'Noor', 'ArchivedChatSecret', 0, 0, '', 0);
                """)
        }
        let historyDB = try DatabaseQueue(path: waAccount.appendingPathComponent("banana-history.sqlite").path)
        try await historyDB.write { db in
            try db.execute(sql: """
                CREATE TABLE history_classification(chat TEXT NOT NULL, id TEXT NOT NULL, source TEXT NOT NULL, kind TEXT NOT NULL, PRIMARY KEY(chat, id, source)) WITHOUT ROWID;
                INSERT INTO history_classification VALUES('noor@s.whatsapp.net', 'm-restricted', 'restriction', 'hidden');
                """)
        }

        let waDocs = PersonalVocabularyWhatsAppReader.loadDocuments(whatsappRoot: waRoot)
        XCTAssertEqual(waDocs.count, 1)
        XCTAssertEqual(waDocs[0].timestampMs, 1_780_000_000_000)
        XCTAssertTrue(waDocs[0].text.contains("HeliosBio"))

        let notesURL = root.appendingPathComponent("notes.sqlite")
        let notesRepo = try NoteRepository(url: notesURL, legacyURL: root.appendingPathComponent("notes.json"))
        let activeNote = VoiceNote(
            audioFilename: "a.m4a",
            transcript: "Checked FluidAudio CTC lattice.",
            kind: .meeting,
            context: VoiceNote.Context(eventTitle: "KestrelDB Sync", attendees: ["Soren Lindqvist"]),
            status: .transcribed,
            userNotes: "Follow up on SOC2 evidence"
        )
        var archivedNote = VoiceNote(audioFilename: "b.m4a", transcript: "ArchivedNoteNoise", status: .transcribed)
        archivedNote.archivedAt = Date()
        try notesRepo.upsert([activeNote, archivedNote])

        let noteDocs = PersonalVocabularyNotesReader.loadDocuments(notesDatabaseURL: notesURL)
        XCTAssertEqual(noteDocs.count, 1)
        XCTAssertEqual(noteDocs[0].namedPeople, ["Soren Lindqvist"])
        XCTAssertTrue(noteDocs[0].text.contains("FluidAudio"))
        XCTAssertTrue(noteDocs[0].text.contains("SOC2"))

        let contextDir = root.appendingPathComponent("PersonalContext")
        let contextStore = PersonalContextStore(baseDirectory: contextDir)
        var profile = PersonalContextProfile.empty(account: "noor@plan.example")
        profile.frequentContacts = [
            ContactRelationship(
                email: "tarek@veloxgrid.example",
                name: "Tarek Mansour",
                interactionCount: 5,
                lastInteractionDay: "2026-12-01",
                contextLabel: "VeloxGrid Weekly",
                recencyScore: 1.0
            )
        ]
        profile.recurringWorkflows = [
            RecurringWorkflow(
                title: "Solstice Review",
                source: "calendar",
                cadence: "weekly",
                typicalTime: "10:00",
                durationMinutes: 30,
                calendarTitle: "Work",
                occurrenceCount: 4
            )
        ]
        try contextStore.save(profile)
        let profileTerms = VoiceVocabulary.personalContextTerms(in: contextDir)
        XCTAssertTrue(profileTerms.contains("Tarek Mansour"))
        XCTAssertTrue(profileTerms.contains("Solstice Review"))
    }

    @MainActor
    func testVoiceVocabularyDerivedSnapshotMeetingBoostSuppressionAndContextHints() {
        let suiteName = "vocab-derived-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("VocabSnapshot-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let snapshotURL = tempDir.appendingPathComponent("derived-vocabulary.json")

        let vocab = VoiceVocabulary(defaults: defaults, derivedFileURL: snapshotURL)
        vocab.addTerm("CustomPinnedTerm")
        vocab.replaceDerivedSnapshot(DerivedVocabularySnapshot(
            schemaVersion: DerivedVocabularySnapshot.currentSchemaVersion,
            updatedAtMs: 1_780_000_000_000,
            entries: [
                DerivedVocabularyEntry(term: "GlobalTopic", category: .domainWord, score: 9.0, occurrences: 10, distinctContexts: 5, lastSeenMs: 1, sources: ["mail"], contactKeys: ["other@company.example"]),
                DerivedVocabularyEntry(term: "VeloxGrid", category: .organization, score: 3.0, occurrences: 3, distinctContexts: 2, lastSeenMs: 1, sources: ["mail"], contactKeys: ["noor@veloxgrid.example", "noor"]),
                DerivedVocabularyEntry(term: "NoisyEntry", category: .domainWord, score: 8.0, occurrences: 4, distinctContexts: 3, lastSeenMs: 1, sources: ["whatsapp"], contactKeys: []),
                DerivedVocabularyEntry(term: "OKR", category: .acronym, score: 7.0, occurrences: 4, distinctContexts: 2, lastSeenMs: 1, sources: ["mail"], contactKeys: []),
                DerivedVocabularyEntry(term: "or", category: .acronym, score: 7.0, occurrences: 4, distinctContexts: 2, lastSeenMs: 1, sources: ["mail"], contactKeys: []),
            ]
        ))

        let boosted = vocab.meetingBoostTerms(eventTitle: "Weekly Sync", attendees: ["Noor Haddad <noor@veloxgrid.example>"])
        if let veloxIdx = boosted.firstIndex(of: "VeloxGrid"),
           let globalIdx = boosted.firstIndex(of: "GlobalTopic") {
            XCTAssertLessThan(veloxIdx, globalIdx)
        } else {
            XCTFail("Expected both meeting-specific and global derived terms")
        }

        vocab.suppressDerivedTerm("NoisyEntry")
        XCTAssertFalse(vocab.visibleDerivedEntries.map(\.term).contains("NoisyEntry"))
        XCTAssertFalse(vocab.effectiveTerms().contains("NoisyEntry"))
        XCTAssertFalse(VoiceVocabulary.currentSnapshotTerms(defaults: defaults, derivedFileURL: snapshotURL).contains("NoisyEntry"))

        vocab.restoreSuppressedTerm("NoisyEntry")
        XCTAssertTrue(vocab.visibleDerivedEntries.map(\.term).contains("NoisyEntry"))

        let corrected = VoiceVocabulary.correct(
            "Check veloxgrit and okr or in us at today.",
            terms: VoiceVocabulary.currentSnapshotTerms(defaults: defaults, derivedFileURL: snapshotURL)
        )
        XCTAssertEqual(corrected, "Check VeloxGrid and OKR or in us at today.")

        let phraseAndCompoundTerms = [
            "Board Packet", "Project Solstice", "Quarterly Sync", "Lukas Bauer",
            "SwiftUI", "CoreML", "KestrelDB", "HeliosBio", "SOC2", "FluidAudio",
        ]
        let negativeSentence = "They will pay for the swift wheel alignment while a bird sits in a winter solstice pocket with paper on a quarterly catalog board member desk."
        XCTAssertEqual(VoiceVocabulary.correct(negativeSentence, terms: phraseAndCompoundTerms), negativeSentence)

        let splitCompounds = "Ask Swift UI about core ML, Kestral DB, Helios Bio, SOC 2, and fluid audio."
        XCTAssertEqual(
            VoiceVocabulary.correct(splitCompounds, terms: phraseAndCompoundTerms),
            "Ask SwiftUI about CoreML, KestrelDB, HeliosBio, SOC2, and FluidAudio."
        )

        let compoundWords = [
            TranscriptWord(text: "Use", start: 0.0, end: 0.2, speaker: 0),
            TranscriptWord(text: "core", start: 0.2, end: 0.5, speaker: 0),
            TranscriptWord(text: "ML,", start: 0.5, end: 0.9, speaker: 0),
            TranscriptWord(text: "Kestral", start: 1.0, end: 1.3, speaker: 0),
            TranscriptWord(text: "DB.", start: 1.3, end: 1.7, speaker: 0),
        ]
        let mergedWords = VoiceVocabulary.correct(words: compoundWords, terms: phraseAndCompoundTerms)
        XCTAssertEqual(mergedWords.map(\.text), ["Use", "CoreML,", "KestrelDB."])
        XCTAssertEqual(mergedWords[1].start, 0.2, accuracy: 0.01)
        XCTAssertEqual(mergedWords[1].end, 0.9, accuracy: 0.01)
        XCTAssertEqual(mergedWords[2].start, 1.0, accuracy: 0.01)
        XCTAssertEqual(mergedWords[2].end, 1.7, accuracy: 0.01)

        let hints = VoiceVocabulary.extractContextHints(from: """
            Today we should follow-up on https://veloxgrid.example/docs and noor@veloxgrid.example.
            Wait for 550e8400-e29b-41d4-a716-446655440000 before Thursday.
            Noor Haddad reviewed FluidAudio and Qwen3.5 metrics for Project Horizon on SOC2 and OKR readiness.
            """)
        XCTAssertTrue(hints.contains("OKR"))
        XCTAssertTrue(hints.contains("SOC2"))
        XCTAssertTrue(hints.contains("FluidAudio"))
        XCTAssertTrue(hints.contains("Qwen3.5"))
        XCTAssertTrue(hints.contains("Noor Haddad"))
        XCTAssertTrue(hints.contains("Project Horizon"))
        XCTAssertFalse(hints.contains("Today"))
        XCTAssertFalse(hints.contains("Thursday"))
        XCTAssertFalse(hints.contains("follow-up"))
    }

    func testParakeetVocabularyBoosterApplyPatchesPreservesTimingsAndPunctuation() {
        let timings = [
            WordTiming(word: "Meet", startTime: 0.0, endTime: 0.3),
            WordTiming(word: "nor", startTime: 0.4, endTime: 0.7),
            WordTiming(word: "hadad,", startTime: 0.7, endTime: 1.1),
            WordTiming(word: "check", startTime: 1.2, endTime: 1.5),
            WordTiming(word: "paraket.", startTime: 1.6, endTime: 2.0),
        ]
        let patches = [
            ParakeetVocabularyBooster.ReplacementPatch(replacementWord: "Noor Haddad", wordRange: 1..<3),
            ParakeetVocabularyBooster.ReplacementPatch(replacementWord: "Parakeet", wordRange: 4..<5),
        ]

        let patched = ParakeetVocabularyBooster.applyPatches(patches, to: timings)
        XCTAssertEqual(patched.map(\.word), ["Meet", "Noor", "Haddad,", "check", "Parakeet."])
        XCTAssertEqual(patched[1].startTime, 0.4, accuracy: 0.01)
        XCTAssertEqual(patched[2].endTime, 1.1, accuracy: 0.01)
        XCTAssertLessThan(patched[1].endTime, patched[2].endTime + 0.001)
        XCTAssertEqual(patched[4].startTime, 1.6, accuracy: 0.01)
        XCTAssertEqual(patched[4].endTime, 2.0, accuracy: 0.01)
    }

    @MainActor
    func testPodcastBoostTermsExtractsShowAndEpisodeContextWithoutLeakingPrivateContacts() throws {
        let suiteName = "podcast-vocab-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let snapshotDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let snapshotURL = snapshotDir.appending(path: "derived-vocabulary.json")
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: snapshotDir)
        }

        let vocab = VoiceVocabulary(defaults: defaults, derivedFileURL: snapshotURL)
        vocab.addTerm("VoiceTermManual")
        vocab.replaceDerivedSnapshot(DerivedVocabularySnapshot(
            schemaVersion: DerivedVocabularySnapshot.currentSchemaVersion,
            updatedAtMs: 1_000_000,
            entries: [
                DerivedVocabularyEntry(
                    term: "PrivateContactName",
                    category: .person,
                    score: 100,
                    occurrences: 5,
                    distinctContexts: 3,
                    lastSeenMs: 1_000_000,
                    sources: ["mail"],
                    contactKeys: ["private@plan.example"]
                )
            ]
        ))

        let trailingSponsor = String(repeating: "Sponsored by AcmeWidgets. ", count: 140)
        let summary = """
        <p>Guest <strong>Priya Nair</strong> joins host to discuss <a href="https://kestreldb.example/docs">KestrelDB</a> &amp; CoreML Latency &quot;SOC2&quot;.</p>
        <p>Check https://sponsor.example/offer for links.</p>
        \(trailingSponsor)SponsorTailToken shouldStayOut.
        """
        let terms = vocab.podcastBoostTerms(
            podcastTitle: "Swift Systems Show",
            author: "Noor Haddad",
            episodeTitle: "Scaling TrellisPay with HarborMesh",
            summary: summary
        )

        XCTAssertTrue(terms.contains("VoiceTermManual"))
        XCTAssertTrue(terms.contains("Swift Systems Show"))
        XCTAssertTrue(terms.contains("Noor Haddad"))
        XCTAssertTrue(terms.contains("TrellisPay"))
        XCTAssertTrue(terms.contains("HarborMesh"))
        XCTAssertTrue(terms.contains("Priya Nair"))
        XCTAssertTrue(terms.contains("KestrelDB"))
        XCTAssertTrue(terms.contains("CoreML"))
        XCTAssertTrue(terms.contains("SOC2"))
        XCTAssertFalse(terms.contains("PrivateContactName"))
        XCTAssertFalse(terms.contains("SponsorTailToken"))
        XCTAssertFalse(terms.contains { $0.contains("http") || $0.contains("<p>") || $0.contains("&amp;") })
    }

    private func assertSearchOnlyPlan(
        _ db: Database,
        sql: String,
        arguments: StatementArguments,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let rows = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
        let details = rows.compactMap { $0["detail"] as String? }
        let joined = details.joined(separator: "\n")
        XCTAssertTrue(details.contains(where: { $0.contains("SEARCH") }), "\(label) missing SEARCH: \(joined)", file: file, line: line)
        XCTAssertFalse(joined.contains("SCAN"), "\(label) unexpectedly used SCAN: \(joined)", file: file, line: line)
        XCTAssertFalse(joined.contains("TEMP B-TREE"), "\(label) unexpectedly used TEMP B-TREE: \(joined)", file: file, line: line)
    }
}
#endif
