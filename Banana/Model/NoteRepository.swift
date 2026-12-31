#if BANANA_MODULE_NOTES
import Foundation
import GRDB

final class NoteRepository: @unchecked Sendable {
    private let database: DatabaseQueue
    struct Page: Sendable {
        let rows: [VoiceNote]
        let total: Int
    }

    init(url: URL, legacyURL: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        #if os(iOS)
        configuration.observesSuspensionNotifications = true
        #endif
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA cache_size = -2048")
            db.add(function: DatabaseFunction("localizedContains", argumentCount: 2, pure: false) { values in
                guard let textData = Data.fromDatabaseValue(values[0]),
                      let queryData = Data.fromDatabaseValue(values[1]),
                      let text = String(data: textData, encoding: .utf8),
                      let query = String(data: queryData, encoding: .utf8) else { return false }
                return (text as NSString).localizedCaseInsensitiveContains(query)
            })
        }
        database = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration)
        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path(percentEncoded: false) + suffix
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: path)
            }
        }
        #endif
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
            let rows = try Row.fetchAll(db, sql: "SELECT id, payload FROM notes")
            let decoder = JSONDecoder()
            for row in rows {
                guard let id: String = row["id"],
                      let payload: Data = row["payload"],
                      let note = try? decoder.decode(VoiceNote.self, from: payload) else { continue }
                let ascii = Self.searchableFields(of: note).allSatisfy(Self.isPrintableASCII)
                try db.execute(
                    sql: "UPDATE notes SET kind = ?, eventId = ?, eventTitle = ?, userNotes = ?, searchASCII = ? WHERE id = ?",
                    arguments: [
                        note.kind.rawValue,
                        note.context?.eventID,
                        note.context?.eventTitle.map { Data($0.utf8) },
                        note.userNotes.map { Data($0.utf8) },
                        ascii,
                        id,
                    ]
                )
            }
        }
        migrator.registerMigration("notes-fts-trigram-v3") { db in
            try db.execute(sql: """
                UPDATE notes SET
                    transcript = CASE WHEN typeof(transcript) = 'blob' THEN CAST(transcript AS TEXT) ELSE transcript END,
                    episodeTitle = CASE WHEN typeof(episodeTitle) = 'blob' THEN CAST(episodeTitle AS TEXT) ELSE episodeTitle END,
                    podcastTitle = CASE WHEN typeof(podcastTitle) = 'blob' THEN CAST(podcastTitle AS TEXT) ELSE podcastTitle END,
                    excerpt = CASE WHEN typeof(excerpt) = 'blob' THEN CAST(excerpt AS TEXT) ELSE excerpt END,
                    eventTitle = CASE WHEN typeof(eventTitle) = 'blob' THEN CAST(eventTitle AS TEXT) ELSE eventTitle END,
                    userNotes = CASE WHEN typeof(userNotes) = 'blob' THEN CAST(userNotes AS TEXT) ELSE userNotes END
                WHERE typeof(transcript) = 'blob'
                   OR typeof(episodeTitle) = 'blob'
                   OR typeof(podcastTitle) = 'blob'
                   OR typeof(excerpt) = 'blob'
                   OR typeof(eventTitle) = 'blob'
                   OR typeof(userNotes) = 'blob';
                CREATE INDEX notesNonASCII ON notes(archived, created DESC, id) WHERE searchASCII = 0;
                CREATE VIRTUAL TABLE notes_fts USING fts5(
                    transcript,
                    episodeTitle,
                    podcastTitle,
                    excerpt,
                    eventTitle,
                    userNotes,
                    content='notes',
                    content_rowid='rowid',
                    tokenize='trigram'
                );
                INSERT INTO notes_fts(notes_fts) VALUES('rebuild');
                CREATE TRIGGER notes_fts_insert AFTER INSERT ON notes BEGIN
                    INSERT INTO notes_fts(rowid, transcript, episodeTitle, podcastTitle, excerpt, eventTitle, userNotes)
                    VALUES (new.rowid, new.transcript, new.episodeTitle, new.podcastTitle, new.excerpt, new.eventTitle, new.userNotes);
                END;
                CREATE TRIGGER notes_fts_delete AFTER DELETE ON notes BEGIN
                    INSERT INTO notes_fts(notes_fts, rowid, transcript, episodeTitle, podcastTitle, excerpt, eventTitle, userNotes)
                    VALUES ('delete', old.rowid, old.transcript, old.episodeTitle, old.podcastTitle, old.excerpt, old.eventTitle, old.userNotes);
                END;
                CREATE TRIGGER notes_fts_update AFTER UPDATE OF transcript, episodeTitle, podcastTitle, excerpt, eventTitle, userNotes ON notes
                WHEN old.transcript IS NOT new.transcript
                  OR old.episodeTitle IS NOT new.episodeTitle
                  OR old.podcastTitle IS NOT new.podcastTitle
                  OR old.excerpt IS NOT new.excerpt
                  OR old.eventTitle IS NOT new.eventTitle
                  OR old.userNotes IS NOT new.userNotes
                BEGIN
                    INSERT INTO notes_fts(notes_fts, rowid, transcript, episodeTitle, podcastTitle, excerpt, eventTitle, userNotes)
                    VALUES ('delete', old.rowid, old.transcript, old.episodeTitle, old.podcastTitle, old.excerpt, old.eventTitle, old.userNotes);
                    INSERT INTO notes_fts(rowid, transcript, episodeTitle, podcastTitle, excerpt, eventTitle, userNotes)
                    VALUES (new.rowid, new.transcript, new.episodeTitle, new.podcastTitle, new.excerpt, new.eventTitle, new.userNotes);
                END;
                """)
        }
        try migrator.migrate(database)
        let imported = try database.read { try Bool.fetchOne($0, sql: "SELECT EXISTS(SELECT 1 FROM noteState WHERE key = 'imported')")! }
        if !imported {
            try database.write { db in
                if FileManager.default.fileExists(atPath: legacyURL.path(percentEncoded: false)) {
                    try JSONRecordStream.forEach(at: legacyURL) { data in
                        try Self.upsert(JSONDecoder().decode(VoiceNote.self, from: data), db: db)
                    }
                }
                try db.execute(sql: "INSERT INTO noteState VALUES ('imported')")
            }
        }
    }

    private static func searchableFields(of note: VoiceNote) -> [String] {
        [
            note.transcript,
            note.context?.episodeTitle,
            note.context?.podcastTitle,
            note.context?.transcriptExcerpt,
            note.context?.eventTitle,
            note.userNotes,
        ].compactMap { $0 }
    }

    private static func upsert(_ note: VoiceNote, db: Database) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let ascii = searchableFields(of: note).allSatisfy(Self.isPrintableASCII)
        let statement = try db.cachedStatement(sql: """
            INSERT INTO notes (
                id, created, archived, updated, episode, pending, missingExcerpt,
                transcript, episodeTitle, podcastTitle, excerpt, searchASCII, payload,
                kind, eventId, eventTitle, userNotes
            ) VALUES (
                ?, ?, ?, ?, ?, ?, ?,
                CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT),
                ?, ?, ?, ?, CAST(? AS TEXT), CAST(? AS TEXT)
            )
            ON CONFLICT(id) DO UPDATE SET created=excluded.created, archived=excluded.archived,
            updated=excluded.updated, episode=excluded.episode, pending=excluded.pending,
            missingExcerpt=excluded.missingExcerpt, transcript=excluded.transcript,
            episodeTitle=excluded.episodeTitle, podcastTitle=excluded.podcastTitle,
            excerpt=excluded.excerpt, searchASCII=excluded.searchASCII, payload=excluded.payload,
            kind=excluded.kind, eventId=excluded.eventId, eventTitle=excluded.eventTitle, userNotes=excluded.userNotes
            WHERE ROUND((excluded.updated + 978307200) * 1000) >= ROUND((notes.updated + 978307200) * 1000)
              AND excluded.payload != notes.payload
            """)
        try statement.execute(arguments: [note.id.uuidString, note.createdAt.timeIntervalSinceReferenceDate,
                               note.archivedAt != nil, note.syncDate.timeIntervalSinceReferenceDate,
                               note.context?.episodeID, note.status == .pendingTranscription,
                               note.context?.transcriptExcerpt?.isEmpty != false,
                               note.transcript.map { Data($0.utf8) },
                               note.context?.episodeTitle.map { Data($0.utf8) },
                               note.context?.podcastTitle.map { Data($0.utf8) },
                               note.context?.transcriptExcerpt.map { Data($0.utf8) },
                               ascii,
                               try encoder.encode(note),
                               note.kind.rawValue,
                               note.context?.eventID,
                               note.context?.eventTitle.map { Data($0.utf8) },
                               note.userNotes.map { Data($0.utf8) }])
    }

    @discardableResult func upsert(_ notes: [VoiceNote]) throws -> Bool {
        try apply(notes)
    }

    @discardableResult func apply(_ notes: [VoiceNote], removing ids: [UUID] = [], enqueueReminders: Bool = false) throws -> Bool {
        try database.write { db in
            var changed = false
            for id in ids {
                try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id.uuidString])
                changed = changed || db.changesCount > 0
            }
            for note in notes {
                try Self.upsert(note, db: db)
                changed = changed || db.changesCount > 0
                if enqueueReminders {
                    try db.execute(sql: "INSERT OR IGNORE INTO noteReminderOutbox VALUES (?)", arguments: [note.id.uuidString])
                }
            }
            return changed
        }
    }

    @discardableResult func remove(_ id: UUID) throws -> Bool {
        try database.write { db in
            try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id.uuidString])
            return db.changesCount > 0
        }
    }

    func pendingReminders(limit: Int = 32) throws -> [VoiceNote] {
        try database.read { db in
            try Data.fetchAll(db, sql: "SELECT notes.payload FROM noteReminderOutbox AS pending CROSS JOIN notes ON notes.id = pending.id ORDER BY pending.rowid LIMIT ?",
                              arguments: [limit]).map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        }
    }

    func acknowledgeReminder(for expected: VoiceNote, identifier: String) throws -> VoiceNote? {
        try database.write { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM notes WHERE id = ?", arguments: [expected.id.uuidString]),
                  var current = try? JSONDecoder().decode(VoiceNote.self, from: data), current == expected else { return nil }
            current.reminderID = identifier
            try Self.upsert(current, db: db)
            try db.execute(sql: "DELETE FROM noteReminderOutbox WHERE id = ?", arguments: [expected.id.uuidString])
            return current
        }
    }

    func note(_ id: UUID) throws -> VoiceNote? {
        try database.read { db in
            try Data.fetchOne(db, sql: "SELECT payload FROM notes WHERE id = ?", arguments: [id.uuidString])
                .map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        }
    }

    func count(archived: Bool? = nil) throws -> Int {
        try database.read { db in
            if let archived { return try Int.fetchOne(db, sql: "SELECT count(*) FROM notes WHERE archived = ?", arguments: [archived])! }
            return try Int.fetchOne(db, sql: "SELECT count(*) FROM notes")!
        }
    }

    func ids(pending: Bool = false, missingExcerptFor episode: String? = nil) throws -> [UUID] {
        try database.read { db in
            let clause = episode != nil ? " WHERE episode = ? AND missingExcerpt = 1" : pending ? " WHERE pending = 1" : ""
            var args: StatementArguments = []
            if let episode { args = [episode] }
            return try String.fetchAll(db, sql: "SELECT id FROM notes\(clause) ORDER BY created DESC, id", arguments: args)
                .compactMap(UUID.init(uuidString:))
        }
    }

    func missingEpisodeIDs() throws -> [String] {
        try database.read { try String.fetchAll($0, sql: "SELECT DISTINCT episode FROM notes WHERE missingExcerpt = 1 AND episode IS NOT NULL") }
    }

    static let eventNotesSQL = "SELECT payload FROM notes WHERE eventId = ? ORDER BY created DESC, id"

    func notes(forEventID eventID: String) throws -> [VoiceNote] {
        try database.read { db in
            try Data.fetchAll(db, sql: Self.eventNotesSQL, arguments: [eventID])
                .map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        }
    }

    func explainQueryPlan(sql: String, arguments: StatementArguments = []) throws -> [String] {
        try database.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
                .compactMap { $0["detail"] as? String }
        }
    }

    func pageStatements(search: String, archived: Bool, offset: Int = 0, limit: Int = 100,
                        filter: LiveFilter? = nil, kind: VoiceNote.Kind? = nil, eventID: String? = nil) throws -> (page: Page, statements: [String]) {
        final class StatementCollector: @unchecked Sendable {
            var statements: [String] = []
        }
        return try database.read { db in
            let collector = StatementCollector()
            db.trace(options: .statement) { event in
                collector.statements.append(event.description)
            }
            defer { db.trace(options: []) { _ in } }
            let page = try Self.selectPage(db, search: search, archived: archived, offset: offset,
                                           limit: limit, filter: filter, kind: kind, eventID: eventID, countMatches: true)
            return (page, collector.statements)
        }
    }

    func page(search: String, archived: Bool, offset: Int = 0, limit: Int = 100,
              filter: LiveFilter? = nil, kind: VoiceNote.Kind? = nil, eventID: String? = nil) throws -> Page {
        try database.read {
            try Self.selectPage($0, search: search, archived: archived, offset: offset,
                                limit: limit, filter: filter, kind: kind, eventID: eventID, countMatches: true)
        }
    }

    func searchResults(_ query: String, limit: Int, kind: VoiceNote.Kind? = nil, eventID: String? = nil) async throws -> [VoiceNote] {
        try await database.read {
            try Self.selectPage($0, search: query, archived: false, offset: 0,
                                limit: limit, filter: nil, kind: kind, eventID: eventID, countMatches: false).rows
        }
    }

    private static let searchFields = ["transcript", "episodeTitle", "podcastTitle", "excerpt", "eventTitle", "userNotes"]
    private static let asciiCandidates = searchFields.map {
        "(\($0) IS NOT NULL AND instr(lower(\($0)), ?) > 0)"
    }.joined(separator: " OR ")
    private static let localizedMatches = searchFields.map {
        "(\($0) IS NOT NULL AND localizedContains(CAST(\($0) AS BLOB), ?))"
    }.joined(separator: " OR ")

    static func pageClauseAndArguments(
        search: String,
        archived: Bool,
        filter: LiveFilter? = nil,
        kind: VoiceNote.Kind? = nil,
        eventID: String? = nil
    ) -> (clause: String, arguments: StatementArguments)? {
        if let filter, !filter.canRun { return nil }
        if let value = filter?.value("archived"), (value == "true") != archived { return nil }
        let texts = filter.map { $0.terms.filter { $0.field == "text" }.map(\.value) } ?? (search.isEmpty ? [] : [search])
        let ftsQueries = texts.map(Self.ftsCandidateQuery(for:))
        let hasFTSTerm = ftsQueries.contains { $0 != nil }
        let hasEventFilter = eventID.map { !$0.isEmpty } ?? false
        var clauses: [String] = []
        var arguments: StatementArguments = []
        if let eventID, !eventID.isEmpty {
            clauses.append("eventId = ?")
            arguments += [eventID]
        }
        if let kind {
            clauses.append(hasFTSTerm && !hasEventFilter ? "+kind = ?" : "kind = ?")
            arguments += [kind.rawValue]
        }
        clauses.append(hasFTSTerm && !hasEventFilter ? "+archived = ?" : "archived = ?")
        arguments += [archived]
        if let interval = filter?.interval() {
            clauses.append("created >= ? AND created < ?")
            arguments += [interval.start.timeIntervalSinceReferenceDate, interval.end.timeIntervalSinceReferenceDate]
        }
        for (term, ftsQuery) in zip(texts, ftsQueries) {
            if let ftsQuery {
                clauses.append("rowid IN (SELECT rowid FROM notes_fts WHERE notes_fts MATCH ? UNION SELECT rowid FROM notes WHERE searchASCII = 0 AND archived = ?)")
                arguments += [ftsQuery, archived]
            } else if Self.isPrintableASCII(term) {
                clauses.append("(searchASCII = 0 OR " + asciiCandidates + ")")
                let folded = term.lowercased()
                arguments += StatementArguments(Array(repeating: folded, count: searchFields.count))
            }
            clauses.append("(" + localizedMatches + ")")
            let bytes = Data(term.utf8)
            arguments += StatementArguments(Array(repeating: bytes, count: searchFields.count))
        }
        return (clauses.joined(separator: " AND "), arguments)
    }

    static func pageSQL(clause: String, countMatches: Bool) -> String {
        if countMatches {
            return "SELECT payload, COUNT(*) OVER() AS totalCount FROM notes WHERE \(clause) ORDER BY created DESC, id LIMIT ? OFFSET ?"
        }
        return "SELECT payload FROM notes WHERE \(clause) ORDER BY created DESC, id LIMIT ? OFFSET ?"
    }

    private static func selectPage(_ db: Database, search: String, archived: Bool, offset: Int,
                                   limit: Int, filter: LiveFilter?, kind: VoiceNote.Kind?, eventID: String?, countMatches: Bool) throws -> Page {
        guard let (clause, arguments) = pageClauseAndArguments(
            search: search,
            archived: archived,
            filter: filter,
            kind: kind,
            eventID: eventID
        ) else {
            return Page(rows: [], total: 0)
        }
        let limit = max(0, limit)
        let offset = max(0, offset)
        let decoder = JSONDecoder()
        if !countMatches {
            let rows = try Data.fetchAll(db, sql: pageSQL(clause: clause, countMatches: false), arguments: arguments + [limit, offset])
                .map { try decoder.decode(VoiceNote.self, from: $0) }
            return Page(rows: rows, total: rows.count)
        }
        if limit == 0 {
            let total = try Int.fetchOne(db, sql: "SELECT count(*) FROM notes WHERE \(clause)", arguments: arguments)!
            return Page(rows: [], total: total)
        }
        let fetched = try Row.fetchAll(db, sql: pageSQL(clause: clause, countMatches: true), arguments: arguments + [limit, offset])
        if let first = fetched.first {
            let total: Int = first["totalCount"]
            let rows = try fetched.map { row -> VoiceNote in
                let payload: Data = row["payload"]
                return try decoder.decode(VoiceNote.self, from: payload)
            }
            return Page(rows: rows, total: total)
        }
        if offset == 0 {
            return Page(rows: [], total: 0)
        }
        let total = try Int.fetchOne(db, sql: "SELECT count(*) FROM notes WHERE \(clause)", arguments: arguments)!
        return Page(rows: [], total: total)
    }

    private static func ftsPhrase(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func ftsCandidateQuery(for term: String) -> String? {
        guard term.count >= 3 else { return nil }
        guard !term.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
        }) else { return nil }
        if isPrintableASCII(term) {
            return ftsPhrase(term)
        }
        let folded = term.folding(options: .caseInsensitive, locale: nil)
        if isPrintableASCII(folded) {
            guard folded.count >= 3 else { return nil }
            return "\(ftsPhrase(term)) OR \(ftsPhrase(folded))"
        }
        return ftsPhrase(term)
    }

    private static func isPrintableASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { (32...126).contains($0) }
    }

    func all() throws -> [VoiceNote] {
        try database.read { db in
            try Data.fetchAll(db, sql: "SELECT payload FROM notes ORDER BY created DESC, id")
                .map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        }
    }

    enum MigrationError: LocalizedError {
        case unreadableRecords
        var errorDescription: String? { "Some saved notes could not be read. The original notes file has been preserved." }
    }
}
#endif
