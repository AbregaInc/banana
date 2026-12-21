import GRDB
import XCTest

final class NoteRepositoryTests: XCTestCase {
    func testVisibleMatchesPreserveWordsAccentsAndRepeatedPhrases() {
        let text = "🥐 Café visit, then CAFÉ visit"
        let matches = VoiceNote.visibleMatches(in: text, terms: ["", "café visit", "hidden"])
        XCTAssertEqual(matches.map { String(text[$0]) }, ["Café visit", "CAFÉ visit"])
        XCTAssertTrue(VoiceNote.visibleMatches(in: text, terms: []).isEmpty)
        XCTAssertTrue(VoiceNote.visibleMatches(in: text, terms: ["cafe"]).isEmpty)
    }

    private func make(_ values: [VoiceNote] = []) throws -> (NoteRepository, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteRepositoryTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent("notes.json")
        try JSONEncoder().encode(values).write(to: legacy)
        return (try NoteRepository(url: root.appendingPathComponent("notes.sqlite"), legacyURL: legacy), legacy)
    }

    func testReminderLinksOpenOnlyTheCorrectVariantAndRejectMalformedTargets() throws {
        let id = UUID()
        for beta in [false, true] {
            let url = NoteReminderLink.url(id, beta: beta)
            XCTAssertEqual(NoteReminderLink.noteID(url, beta: beta), id)
            XCTAssertNil(NoteReminderLink.noteID(url, beta: !beta))
            XCTAssertNil(NoteReminderLink.noteID(URL(string: url.absoluteString + "/extra")!, beta: beta))
            XCTAssertNil(NoteReminderLink.noteID(URL(string: url.absoluteString + "?action=delete")!, beta: beta))
        }
    }

    func testBoundedSearchMatchesTheCountedPage() async throws {
        let samples = (0..<14).map { i in
            VoiceNote(createdAt: Date(timeIntervalSinceReferenceDate: Double(i)), audioFilename: "",
                      transcript: i.isMultiple(of: 2) ? "CAFÉ" : "Not a match", status: .transcribed)
        }
        let (store, legacy) = try make(samples)
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let counted = try store.page(search: "café", archived: false, limit: 5)
        let bounded = try await store.searchResults("café", limit: 5)
        XCTAssertEqual(counted.total, 7)
        XCTAssertEqual(bounded, counted.rows)
        XCTAssertEqual(bounded.count, 5)
    }

    func testShortPageTotalsAcrossArchiveScopes() throws {
        let notes = (0..<12).map { i in
            VoiceNote(createdAt: Date(timeIntervalSince1970: Double(i)), archivedAt: i < 4 ? Date() : nil,
                      audioFilename: "", transcript: "needle", status: .transcribed)
        }
        let (store, legacy) = try make(notes)
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        for archived in [false, true] {
            let expected = notes.reversed().filter { ($0.archivedAt != nil) == archived }
            for (offset, limit) in [(0, 0), (0, 3), (0, 20), (2, 4), (3, 20), (8, 4), (15, 4)] {
                let page = try store.page(search: "needle", archived: archived, offset: offset, limit: limit)
                XCTAssertEqual(page.rows, Array(expected.dropFirst(offset).prefix(limit)))
                XCTAssertEqual(page.total, expected.count)
            }
        }
        XCTAssertEqual(try store.page(search: "missing", archived: false).total, 0)
    }

    func testReminderIntentSurvivesReopenAndAcknowledgesAtomically() throws {
        let (store, legacy) = try make()
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let note = VoiceNote(audioFilename: "", transcript: "Saved first", status: .transcribed)
        try store.apply([note], enqueueReminders: true)
        let reopened = try NoteRepository(url: legacy.deletingLastPathComponent().appendingPathComponent("notes.sqlite"), legacyURL: legacy)
        XCTAssertEqual(try reopened.pendingReminders(), [note])
        XCTAssertEqual(try reopened.acknowledgeReminder(for: note, identifier: "ek-id")?.reminderID, "ek-id")
        XCTAssertTrue(try reopened.pendingReminders().isEmpty)
        XCTAssertEqual(try reopened.note(note.id)?.reminderID, "ek-id")
    }

    func testNewerEditKeepsReminderIntentAndDeletionCancelsIt() throws {
        let (store, legacy) = try make()
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let note = VoiceNote(audioFilename: "", transcript: "Before", status: .transcribed)
        try store.apply([note], enqueueReminders: true)
        var edited = note
        edited.transcript = "After"
        edited.updatedAt = note.syncDate.addingTimeInterval(1)
        try store.apply([edited], enqueueReminders: true)
        XCTAssertNil(try store.acknowledgeReminder(for: note, identifier: "old-ack"))
        XCTAssertEqual(try store.pendingReminders(), [edited])
        try store.remove(note.id)
        XCTAssertTrue(try store.pendingReminders().isEmpty)
        XCTAssertNil(try store.acknowledgeReminder(for: edited, identifier: "late-ack"))
    }

    func testRemoteImportsDoNotEnqueueAndFailedTransactionCreatesNoIntent() throws {
        let (store, legacy) = try make()
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let note = VoiceNote(audioFilename: "", transcript: "Remote", status: .transcribed)
        try store.apply([note])
        XCTAssertTrue(try store.pendingReminders().isEmpty)
        var invalid = VoiceNote(audioFilename: "", transcript: "Cannot encode", status: .transcribed)
        invalid.createdAt = Date(timeIntervalSinceReferenceDate: .infinity)
        XCTAssertThrowsError(try store.apply([note, invalid], enqueueReminders: true))
        XCTAssertTrue(try store.pendingReminders().isEmpty, "Note and intent roll back together")
        XCTAssertNil(try store.note(invalid.id))
    }

    func testCanonicalEchoDoesNotLoseAnEditAtTheSameWireTimestamp() throws {
        let (store, legacy) = try make()
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let stamp = Date(timeIntervalSinceReferenceDate: 814310821.492354)
        let note = VoiceNote(createdAt: stamp, updatedAt: stamp, audioFilename: "fixture.m4a", transcript: "before")
        XCTAssertTrue(try store.upsert([note]))
        var echo = try CanonicalJSON.decode(VoiceNote.self, from: CanonicalJSON.value(of: note))
        XCTAssertLessThan(echo.syncDate, note.syncDate, "fixture exercises canonical millisecond rounding")
        echo.transcript = "after"
        XCTAssertFalse(note.isNewerForSync(than: echo))
        XCTAssertTrue(try store.upsert([echo]), "accept the resolved edit at equal wire-clock precision")
        XCTAssertEqual(try store.note(note.id)?.transcript, "after")
        XCTAssertFalse(try store.upsert([echo]), "a repeated echo must not publish another change")
        var older = echo
        older.updatedAt = stamp.addingTimeInterval(-1)
        older.transcript = "stale"
        XCTAssertFalse(try store.upsert([older]), "a genuinely older edit still loses")
    }

    func testLiveDateAndMultipleTextPredicatesRunBeforePaging() throws {
        let today = Calendar.current.startOfDay(for: Date())
        let old = Calendar.current.date(byAdding: .day, value: -2, to: today)!
        let notes = (0..<205).map { i in VoiceNote(createdAt: i == 0 ? old : today, audioFilename: "", transcript: i == 1 ? "physical" : "physical therapy", status: .transcribed) }
        let (store, _) = try make(notes)
        let filter = LiveFilter(scope: "notes", terms: [.init(field: "date", op: "in", value: "today"), .init(field: "text", op: "contains", value: "physical"), .init(field: "text", op: "contains", value: "therapy")])
        let page = try store.page(search: "", archived: false, filter: filter)
        XCTAssertEqual(page.total, 203)
        XCTAssertEqual(page.rows.count, 100)
        XCTAssertTrue(page.rows.allSatisfy { $0.createdAt == today && $0.transcript == "physical therapy" })
        XCTAssertEqual(try store.page(search: "", archived: false, offset: 200, filter: filter).rows.count, 3)
        let invalid = LiveFilter(scope: "notes", issues: ["Choose one date"])
        XCTAssertEqual(try store.page(search: "", archived: false, filter: invalid).total, 0)
    }

    func testMigrationPagingLocalizedSearchAndDurableEdits() throws {
        let notes = (0..<251).map { i in
            VoiceNote(createdAt: Date(timeIntervalSince1970: Double(i)), archivedAt: i % 5 == 0 ? Date() : nil,
                      audioFilename: "", transcript: "Café NEEDLE \(i)", status: .transcribed)
        }
        let (store, legacy) = try make(notes)
        let original = try Data(contentsOf: legacy)
        XCTAssertEqual(try store.count(), 251)
        let first = try store.page(search: "needle", archived: false)
        let second = try store.page(search: "needle", archived: false, offset: 100)
        XCTAssertEqual(first.total, 200)
        XCTAssertEqual(first.rows.count, 100)
        XCTAssertEqual(second.rows.count, 100)
        XCTAssertTrue(Set(first.rows.map(\.id)).isDisjoint(with: second.rows.map(\.id)))
        XCTAssertEqual(try store.page(search: "CAFÉ", archived: false).total, 200)
        XCTAssertFalse(try store.upsert([notes[1]]), "An identical sync record must not trigger a redraw")
        var edited = notes[1]
        edited.updatedAt = Date()
        edited.transcript = "Changed"
        XCTAssertTrue(try store.upsert([edited]))
        XCTAssertFalse(try store.upsert([notes[1]]), "An old remote record must not replace a newer edit")
        XCTAssertEqual(try store.page(search: "needle", archived: false).total, 199)
        let reopened = try NoteRepository(url: legacy.deletingLastPathComponent().appendingPathComponent("notes.sqlite"), legacyURL: legacy)
        XCTAssertEqual(try reopened.note(edited.id), edited)
        XCTAssertEqual(try Data(contentsOf: legacy), original)
        XCTAssertTrue(try reopened.remove(edited.id))
        XCTAssertNil(try reopened.note(edited.id))
    }

    func testMalformedMigrationRollsBackAndCanRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteMigration-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent("notes.json")
        let database = root.appendingPathComponent("notes.sqlite")
        let note = VoiceNote(audioFilename: "", transcript: "Preserve me", status: .transcribed)
        var corrupt = Data("[".utf8)
        corrupt.append(try JSONEncoder().encode(note))
        corrupt.append(Data(", {broken]".utf8))
        try corrupt.write(to: legacy)
        XCTAssertThrowsError(try NoteRepository(url: database, legacyURL: legacy))
        XCTAssertEqual(try Data(contentsOf: legacy), corrupt)
        try JSONEncoder().encode([note]).write(to: legacy)
        let repaired = try NoteRepository(url: database, legacyURL: legacy)
        XCTAssertEqual(try repaired.count(), 1)
        XCTAssertEqual(try repaired.note(note.id), note)
    }

    func testContextSearchPendingAndMissingExcerptIndexes() throws {
        let note = VoiceNote(audioFilename: "", context: .init(episodeID: "ep", episodeTitle: "Topic", podcastTitle: "Show", timestamp: 10), status: .pendingTranscription)
        let (store, _) = try make([note])
        XCTAssertEqual(try store.page(search: "topic", archived: false).rows.map(\.id), [note.id])
        XCTAssertEqual(try store.ids(pending: true), [note.id])
        XCTAssertEqual(try store.ids(missingExcerptFor: "ep"), [note.id])
        var done = note
        done.status = .transcribed
        done.context?.transcriptExcerpt = "Ready"
        done.updatedAt = Date()
        try store.upsert([done])
        XCTAssertTrue(try store.ids(pending: true).isEmpty)
        XCTAssertTrue(try store.ids(missingExcerptFor: "ep").isEmpty)
    }

    func testSearchPrefilterMatchesFoundationForUnicodeAndControlCharacters() throws {
        let texts = ["ordinary NEEDLE", "Café", "Cafe\u{301}", "İstanbul", "ı", "I", "Straße", "STRASSE",
                     "Kelvin", "hello\nneedle", "before\0needle", "Æther", "a%b_c", "", "東京"]
        let notes = texts.map { VoiceNote(audioFilename: "", transcript: $0, status: .transcribed) }
        let (store, _) = try make(notes)
        for query in ["needle", "cafe", "CAFÉ", "i", "I", "STRASSE", "k", "ae", "%", "_", "\0", "京"] {
            let expected = Set(notes.filter { $0.transcript!.localizedCaseInsensitiveContains(query) }.map(\.id))
            XCTAssertEqual(Set(try store.page(search: query, archived: false).rows.map(\.id)), expected, query)
        }
    }

    func testTrailingIgnoredSearchCharacterDoesNotCrash() throws {
        let note = VoiceNote(audioFilename: "", transcript: "Café needle", status: .transcribed)
        let (store, _) = try make([note])
        XCTAssertEqual(try store.page(search: "needle\0", archived: false).rows.map(\.id), [note.id])
        XCTAssertTrue(try store.page(search: "missing\0", archived: false).rows.isEmpty)
        let cache = NoteQueryCache()
        XCTAssertEqual(cache.matching([note], search: "needle\0", archived: false).map(\.id), [note.id])
        XCTAssertTrue(cache.matching([note], search: "missing\0", archived: false).isEmpty)
    }

    func testMeetingQueriesUseIndexesInExplainQueryPlan() throws {
        let meeting = VoiceNote(
            audioFilename: "meeting.m4a",
            transcript: "Session confirmed for Cedar on May 12.",
            kind: .meeting,
            source: .mac,
            context: .init(
                eventID: "evt-q3",
                eventTitle: "Q3 Planning",
                eventStart: Date(),
                attendees: ["Noor Haddad"]
            ),
            status: .transcribed,
            timedWords: [
                TranscriptWord(text: "Session", start: 39.0, end: 39.4, speaker: 0),
                TranscriptWord(text: "confirmed", start: 39.5, end: 39.9, speaker: 0),
                TranscriptWord(text: "for", start: 40.0, end: 40.2, speaker: 0),
                TranscriptWord(text: "Cedar.", start: 40.3, end: 40.7, speaker: 0),
                TranscriptWord(text: "What", start: 53.0, end: 53.2, speaker: 1),
                TranscriptWord(text: "time?", start: 53.3, end: 53.6, speaker: 1),
            ],
            speakerNames: [0: "Noor Haddad"],
            userNotes: "Draft venue was Quartz.",
            summary: MeetingSummary(
                overview: "Confirmed Cedar on May 12.",
                decisions: [GroundedItem(text: "Hold session in Cedar on May 12", speaker: "Noor Haddad", timestamp: 39)],
                commitments: [],
                actionItems: []
            )
        )
        let general = VoiceNote(audioFilename: "", transcript: "Buy coffee", kind: .general, status: .transcribed)
        let (store, legacy) = try make([meeting, general])
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }

        let eventPlan = try store.explainQueryPlan(sql: NoteRepository.eventNotesSQL, arguments: ["evt-q3"]).joined(separator: " ")
        XCTAssertTrue(eventPlan.contains("notesEvent"), eventPlan)
        XCTAssertFalse(eventPlan.contains("TEMP B-TREE"), eventPlan)

        let kindPage = try XCTUnwrap(NoteRepository.pageClauseAndArguments(search: "", archived: false, kind: .meeting))
        let kindPlan = try store.explainQueryPlan(
            sql: "SELECT payload FROM notes WHERE \(kindPage.clause) ORDER BY created DESC, id LIMIT ? OFFSET ?",
            arguments: kindPage.arguments + [10, 0]
        ).joined(separator: " ")
        XCTAssertTrue(kindPlan.contains("notesKind"), kindPlan)
        XCTAssertFalse(kindPlan.contains("TEMP B-TREE"), kindPlan)

        let byEvent = try store.notes(forEventID: "evt-q3")
        XCTAssertEqual(byEvent, [meeting])
        XCTAssertEqual(try store.page(search: "", archived: false, kind: .meeting).rows, [meeting])
        XCTAssertEqual(try store.page(search: "Quartz", archived: false, kind: .meeting).rows, [meeting])
        XCTAssertEqual(try store.page(search: "Planning", archived: false).rows, [meeting])

        var withoutAudio = meeting
        withoutAudio.audioFilename = ""
        XCTAssertFalse(withoutAudio.displaysAsWrittenNote)
        XCTAssertEqual(withoutAudio.speakerTurns(), meeting.speakerTurns())
        let written = VoiceNote(audioFilename: "", transcript: "Follow up", context: meeting.context)
        XCTAssertTrue(written.displaysAsWrittenNote)
        XCTAssertEqual(written.context, meeting.context)

        let turns = meeting.speakerTurns()
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0].speaker, "Noor Haddad")
        XCTAssertEqual(turns[0].second, 39)
        XCTAssertEqual(turns[1].speaker, "Speaker 2")
        XCTAssertEqual(turns[1].second, 53)
    }

    func testMeetingMigrationBackfillsExistingRows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteMigrationV2-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("notes.json")
        let database = root.appendingPathComponent("notes.sqlite")
        let note = VoiceNote(
            audioFilename: "m.m4a",
            transcript: "Agreed to review budget Friday.",
            kind: .meeting,
            context: .init(eventID: "evt-legacy", eventTitle: "Budget Review"),
            status: .transcribed,
            userNotes: "Bring Q2 numbers"
        )
        let encoded = try JSONEncoder().encode(note)
        let db = try DatabaseQueue(path: database.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("paged-notes-v1") { db in
            try db.execute(sql: """
                CREATE TABLE noteState (key TEXT PRIMARY KEY);
                CREATE TABLE notes (id TEXT PRIMARY KEY, created DOUBLE NOT NULL, archived INTEGER NOT NULL,
                    updated DOUBLE NOT NULL, episode TEXT, pending INTEGER NOT NULL, missingExcerpt INTEGER NOT NULL,
                    transcript TEXT, episodeTitle TEXT, podcastTitle TEXT, excerpt TEXT,
                    searchASCII INTEGER NOT NULL, payload BLOB NOT NULL);
                CREATE INDEX notesBrowse ON notes(archived, created DESC, id);
                CREATE INDEX notesEpisode ON notes(episode, missingExcerpt);
                CREATE INDEX notesPending ON notes(pending);
                INSERT INTO noteState VALUES ('imported');
                """)
            try db.execute(
                sql: "INSERT INTO notes VALUES (?, ?, 0, ?, NULL, 0, 1, ?, NULL, NULL, NULL, 1, ?)",
                arguments: [
                    note.id.uuidString,
                    note.createdAt.timeIntervalSinceReferenceDate,
                    note.syncDate.timeIntervalSinceReferenceDate,
                    Data("Agreed to review budget Friday.".utf8),
                    encoded,
                ]
            )
        }
        migrator.registerMigration("note-reminder-outbox-v1") { db in
            try db.execute(sql: "CREATE TABLE noteReminderOutbox (id TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE)")
        }
        try migrator.migrate(db)

        let reopened = try NoteRepository(url: database, legacyURL: legacy)
        XCTAssertEqual(try reopened.notes(forEventID: "evt-legacy"), [note])
        XCTAssertEqual(try reopened.page(search: "Q2 numbers", archived: false, kind: .meeting).rows, [note])
    }

    func testMultiKeywordNoteSearchTokenHelpers() throws {
        XCTAssertEqual(VoiceNote.searchTokens(from: "Noor Haddad and Parakeet"), ["noor", "haddad", "parakeet"])
        XCTAssertEqual(VoiceNote.searchTokens(from: "and the"), [])

        let matching = VoiceNote(
            id: UUID(),
            createdAt: .now,
            audioFilename: "",
            transcript: "Noor Haddad tested Parakeet transcription speed.",
            kind: .meeting,
            context: VoiceNote.Context(eventTitle: "Voice Agent Sync"),
            userNotes: "Follow up on latency"
        )
        let partial = VoiceNote(
            id: UUID(),
            createdAt: .now,
            audioFilename: "",
            transcript: "Noor Haddad reviewed calendar triage.",
            kind: .meeting,
            context: VoiceNote.Context(eventTitle: "Calendar Sync")
        )

        XCTAssertTrue(matching.matchesAllSearchTokens(["noor", "haddad", "parakeet"]))
        XCTAssertTrue(matching.matchesAllSearchTokens(["latency", "sync"]))
        XCTAssertFalse(partial.matchesAllSearchTokens(["noor", "haddad", "parakeet"]))
        XCTAssertTrue(partial.matchesAllSearchTokens([]))
    }

    func testFTSMigrationBackfillsV2BlobsAndNormalizesToText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NoteMigrationV3-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("notes.json")
        let database = root.appendingPathComponent("notes.sqlite")
        let meeting = VoiceNote(
            audioFilename: "v2.m4a",
            transcript: "Quarterly roadmap review",
            kind: .meeting,
            context: .init(
                episodeID: "ep-v2",
                episodeTitle: "Episode Highlights",
                podcastTitle: "Systems Cast",
                transcriptExcerpt: "Latency budget excerpt",
                eventID: "evt-v2",
                eventTitle: "Architecture Sync"
            ),
            status: .transcribed,
            userNotes: "Follow up on trigram index"
        )
        let special = VoiceNote(
            audioFilename: "special.m4a",
            transcript: "before\0needle Café",
            status: .transcribed
        )
        let db = try DatabaseQueue(path: database.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("paged-notes-v1") { db in
            try db.execute(sql: """
                CREATE TABLE noteState (key TEXT PRIMARY KEY);
                CREATE TABLE notes (id TEXT PRIMARY KEY, created DOUBLE NOT NULL, archived INTEGER NOT NULL,
                    updated DOUBLE NOT NULL, episode TEXT, pending INTEGER NOT NULL, missingExcerpt INTEGER NOT NULL,
                    transcript TEXT, episodeTitle TEXT, podcastTitle TEXT, excerpt TEXT,
                    searchASCII INTEGER NOT NULL, payload BLOB NOT NULL);
                CREATE INDEX notesBrowse ON notes(archived, created DESC, id);
                CREATE INDEX notesEpisode ON notes(episode, missingExcerpt);
                CREATE INDEX notesPending ON notes(pending);
                INSERT INTO noteState VALUES ('imported');
                """)
        }
        migrator.registerMigration("note-reminder-outbox-v1") { db in
            try db.execute(sql: "CREATE TABLE noteReminderOutbox (id TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE)")
        }
        migrator.registerMigration("meeting-notes-v2") { db in
            try db.execute(sql: """
                ALTER TABLE notes ADD COLUMN kind TEXT NOT NULL DEFAULT 'general';
                ALTER TABLE notes ADD COLUMN eventId TEXT;
                ALTER TABLE notes ADD COLUMN eventTitle TEXT;
                ALTER TABLE notes ADD COLUMN userNotes TEXT;
                CREATE INDEX notesEvent ON notes(eventId, created DESC, id);
                CREATE INDEX notesKind ON notes(kind, archived, created DESC, id);
                """)
            let encoder = JSONEncoder()
            try db.execute(
                sql: "INSERT INTO notes VALUES (?, ?, 0, ?, ?, 0, 0, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?)",
                arguments: [
                    meeting.id.uuidString,
                    meeting.createdAt.timeIntervalSinceReferenceDate,
                    meeting.syncDate.timeIntervalSinceReferenceDate,
                    meeting.context?.episodeID,
                    Data("Quarterly roadmap review".utf8),
                    Data("Episode Highlights".utf8),
                    Data("Systems Cast".utf8),
                    Data("Latency budget excerpt".utf8),
                    try encoder.encode(meeting),
                    meeting.kind.rawValue,
                    meeting.context?.eventID,
                    Data("Architecture Sync".utf8),
                    Data("Follow up on trigram index".utf8),
                ]
            )
            try db.execute(
                sql: "INSERT INTO notes VALUES (?, ?, 0, ?, NULL, 0, 1, ?, NULL, NULL, NULL, 0, ?, 'general', NULL, NULL, NULL)",
                arguments: [
                    special.id.uuidString,
                    special.createdAt.timeIntervalSinceReferenceDate,
                    special.syncDate.timeIntervalSinceReferenceDate,
                    Data("before\0needle Café".utf8),
                    try encoder.encode(special),
                ]
            )
        }
        try migrator.migrate(db)

        let reopened = try NoteRepository(url: database, legacyURL: legacy)
        XCTAssertEqual(try reopened.page(search: "roadmap", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "Highlights", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "Systems", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "excerpt", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "Architecture", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "trigram", archived: false).rows, [meeting])
        XCTAssertEqual(try reopened.page(search: "needle", archived: false).rows, [special])
        XCTAssertEqual(try reopened.page(search: "CAFÉ", archived: false).rows, [special])

        let inspector = try DatabaseQueue(path: database.path)
        try inspector.write { db in
            let types = try String.fetchAll(db, sql: "SELECT typeof(transcript) FROM notes")
            XCTAssertTrue(types.allSatisfy { $0 == "text" })
            try db.execute(sql: "INSERT INTO notes_fts(notes_fts) VALUES('integrity-check')")
        }
    }

    func testFTSTriggersStaySynchronizedAcrossApplyUpdateDeleteAndIgnoredStaleSync() throws {
        let (store, legacy) = try make()
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        let stamp = Date(timeIntervalSinceReferenceDate: 814310821)
        let initial = VoiceNote(
            createdAt: stamp,
            updatedAt: stamp,
            audioFilename: "sync.m4a",
            transcript: "Alpha baseline transcript",
            status: .transcribed,
            userNotes: "Initial remark"
        )
        XCTAssertTrue(try store.apply([initial]))
        XCTAssertEqual(try store.page(search: "baseline", archived: false).rows, [initial])

        var updated = initial
        updated.updatedAt = stamp.addingTimeInterval(10)
        updated.transcript = "Bravo updated transcript"
        updated.userNotes = "Revised remark"
        XCTAssertTrue(try store.apply([updated]))
        XCTAssertTrue(try store.page(search: "baseline", archived: false).rows.isEmpty)
        XCTAssertEqual(try store.page(search: "Bravo", archived: false).rows, [updated])
        XCTAssertEqual(try store.page(search: "Revised", archived: false).rows, [updated])

        var stale = initial
        stale.updatedAt = stamp.addingTimeInterval(-10)
        stale.transcript = "Stale overwritten transcript"
        XCTAssertFalse(try store.apply([stale]))
        XCTAssertTrue(try store.page(search: "Stale", archived: false).rows.isEmpty)
        XCTAssertEqual(try store.page(search: "Bravo", archived: false).rows, [updated])

        XCTAssertTrue(try store.remove(initial.id))
        XCTAssertTrue(try store.page(search: "Bravo", archived: false).rows.isEmpty)

        let inspector = try DatabaseQueue(path: legacy.deletingLastPathComponent().appendingPathComponent("notes.sqlite").path)
        try inspector.write { db in
            try db.execute(sql: "INSERT INTO notes_fts(notes_fts) VALUES('integrity-check')")
        }
    }

    func testSearchQueryPlanUsesFTS5AndSinglePassCount() throws {
        let notes = (0..<12).map { i in
            VoiceNote(
                createdAt: Date(timeIntervalSinceReferenceDate: Double(i)),
                audioFilename: "",
                transcript: "Café NEEDLE sample \(i)",
                status: .transcribed
            )
        }
        let (store, legacy) = try make(notes)
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }

        for term in ["needle", "café"] {
            let pageClause = try XCTUnwrap(NoteRepository.pageClauseAndArguments(search: term, archived: false))
            let plan = try store.explainQueryPlan(
                sql: NoteRepository.pageSQL(clause: pageClause.clause, countMatches: true),
                arguments: pageClause.arguments + [5, 0]
            ).joined(separator: " ")
            XCTAssertTrue(plan.contains("notes_fts"), plan)
            XCTAssertFalse(plan.contains("notesBrowse"), plan)
        }

        let traced = try store.pageStatements(search: "needle", archived: false, offset: 0, limit: 5)
        XCTAssertEqual(traced.page.rows.count, 5)
        XCTAssertEqual(traced.page.total, 12)
        let applicationStatements = traced.statements.filter { !$0.hasPrefix("-- ") }
        XCTAssertEqual(applicationStatements.count, 1, traced.statements.joined(separator: "\n"))
        XCTAssertFalse(traced.statements.contains { $0.lowercased().contains("select count(*)") })
    }

    func testMidWordSubstringsPunctuationAndUnicodeFoldingMatchFoundation() throws {
        let texts = [
            "ordinary NEEDLE",
            "Draft venue was Quartz.",
            "say \"quoted\" value",
            "a*b:c (d) a%b_c",
            "foo AND bar NOT baz",
            "Café",
            "Cafe\u{301}",
            "Straße",
            "STRASSE",
            "Kelvin",
            "kelvin",
            "東京タワー",
        ]
        let notes = texts.map { VoiceNote(audioFilename: "", transcript: $0, status: .transcribed) }
        let (store, legacy) = try make(notes)
        defer { try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }

        let queries = [
            "eedl",
            "uartz",
            "\"quo",
            "a*b",
            "a%b_c",
            "AND",
            "NOT",
            "CAFÉ",
            "café",
            "Straße",
            "STRASSE",
            "Kelvin",
            "kelvin",
            "東京タ",
        ]
        for query in queries {
            let expected = Set(notes.filter { $0.transcript!.localizedCaseInsensitiveContains(query) }.map(\.id))
            XCTAssertEqual(Set(try store.page(search: query, archived: false).rows.map(\.id)), expected, query)
        }
    }
}
