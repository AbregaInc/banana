#if BANANA_MODULE_NOTES
import Foundation
import GRDB

/// Durable notes plus indexed browse pages. Search keeps Foundation's localized substring
/// semantics, but runs on the database queue and decodes only the requested page.
final class NoteRepository: @unchecked Sendable {
    private let database: DatabaseQueue
    struct Page: Sendable {
        let rows: [VoiceNote]
        let total: Int
    }

    init(url: URL, legacyURL: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA cache_size = -2048")
            db.add(function: DatabaseFunction("localizedContains", argumentCount: 2, pure: false) { values in
                // Blob arguments preserve embedded NULs through SQLite/GRDB's C-string bridge.
                guard let textData = Data.fromDatabaseValue(values[0]),
                      let queryData = Data.fromDatabaseValue(values[1]),
                      let text = String(data: textData, encoding: .utf8),
                      let query = String(data: queryData, encoding: .utf8) else { return false }
                // Use Foundation's Boolean API directly. The Swift range bridge can
                // trap on an ignored trailing character (for example "needle\0").
                return (text as NSString).localizedCaseInsensitiveContains(query)
            })
        }
        database = try DatabaseQueue(path: url.path, configuration: configuration)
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
        try migrator.migrate(database)
        let imported = try database.read { try Bool.fetchOne($0, sql: "SELECT EXISTS(SELECT 1 FROM noteState WHERE key = 'imported')")! }
        if !imported {
            try database.write { db in
                if FileManager.default.fileExists(atPath: legacyURL.path) {
                    try JSONRecordStream.forEach(at: legacyURL) { data in
                        try Self.upsert(JSONDecoder().decode(VoiceNote.self, from: data), db: db)
                    }
                }
                try db.execute(sql: "INSERT INTO noteState VALUES ('imported')")
            }
        }
    }

    private static func upsert(_ note: VoiceNote, db: Database) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let ascii = [note.transcript, note.context?.episodeTitle, note.context?.podcastTitle,
                     note.context?.transcriptExcerpt].compactMap { $0 }.allSatisfy(Self.isPrintableASCII)
        let statement = try db.cachedStatement(sql: """
            INSERT INTO notes VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET created=excluded.created, archived=excluded.archived,
            updated=excluded.updated, episode=excluded.episode, pending=excluded.pending,
            missingExcerpt=excluded.missingExcerpt, transcript=excluded.transcript,
            episodeTitle=excluded.episodeTitle, podcastTitle=excluded.podcastTitle,
            excerpt=excluded.excerpt, searchASCII=excluded.searchASCII, payload=excluded.payload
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
                               note.context?.transcriptExcerpt.map { Data($0.utf8) }, ascii, try encoder.encode(note)])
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

    /// Local intent only: remote note imports never create reminders on this device.
    // CROSS JOIN fixes the outer loop to the small outbox. A normal join scanned the
    // entire retained note history before sorting, even with only one pending reminder.
    func pendingReminders(limit: Int = 32) throws -> [VoiceNote] {
        try database.read { db in
            try Data.fetchAll(db, sql: "SELECT notes.payload FROM noteReminderOutbox AS pending CROSS JOIN notes ON notes.id = pending.id ORDER BY pending.rowid LIMIT ?",
                              arguments: [limit]).map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        }
    }

    /// A newer edit made while EventKit was awaiting its fetch keeps its pending intent.
    /// Updating the identifier and removing the intent are one transaction.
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

    func page(search: String, archived: Bool, offset: Int = 0, limit: Int = 100, filter: LiveFilter? = nil) throws -> Page {
        try database.read {
            try Self.selectPage($0, search: search, archived: archived, offset: offset,
                                limit: limit, filter: filter, countMatches: true)
        }
    }

    func searchResults(_ query: String, limit: Int) async throws -> [VoiceNote] {
        try await database.read {
            try Self.selectPage($0, search: query, archived: false, offset: 0,
                                limit: limit, filter: nil, countMatches: false).rows
        }
    }

    // Most notes have no podcast context. Skip absent fields before running a string
    // function or crossing the SQLite-to-Foundation bridge; stored blobs may contain NULs.
    private static let searchFields = ["transcript", "episodeTitle", "podcastTitle", "excerpt"]
    private static let asciiCandidates = searchFields.map {
        "(\($0) IS NOT NULL AND instr(lower(\($0)), ?) > 0)"
    }.joined(separator: " OR ")
    private static let localizedMatches = searchFields.map {
        "(\($0) IS NOT NULL AND localizedContains(CAST(\($0) AS BLOB), ?))"
    }.joined(separator: " OR ")

    private static func selectPage(_ db: Database, search: String, archived: Bool, offset: Int,
                                   limit: Int, filter: LiveFilter?, countMatches: Bool) throws -> Page {
        var clause = "archived = ?"
        var arguments: StatementArguments = [archived]
        if let filter, !filter.canRun { return Page(rows: [], total: 0) }
        if let value = filter?.value("archived"), (value == "true") != archived { return Page(rows: [], total: 0) }
        if let interval = filter?.interval() {
            clause += " AND created >= ? AND created < ?"
            arguments += [interval.start.timeIntervalSinceReferenceDate, interval.end.timeIntervalSinceReferenceDate]
        }
        let texts = filter.map { $0.terms.filter { $0.field == "text" }.map(\.value) } ?? (search.isEmpty ? [] : [search])
        for search in texts {
            // For printable ASCII only, SQLite can reject obvious nonmatches without
            // bridging every field through Foundation. Unicode/control-containing rows
            // always reach the original localized predicate; this is only a prefilter.
            if Self.isPrintableASCII(search) {
                clause += " AND (searchASCII = 0 OR " + asciiCandidates + ")"
                let folded = search.lowercased()
                arguments += [folded, folded, folded, folded]
            }
            clause += " AND (" + localizedMatches + ")"
            let bytes = Data(search.utf8)
            arguments += [bytes, bytes, bytes, bytes]
        }
        let limit = max(0, limit)
        let offset = max(0, offset)
        let pageArguments = arguments + [limit, offset]
        let rows = try Data.fetchAll(db, sql: "SELECT payload FROM notes WHERE \(clause) ORDER BY created DESC, id LIMIT ? OFFSET ?", arguments: pageArguments)
            .map { try JSONDecoder().decode(VoiceNote.self, from: $0) }
        guard countMatches else { return Page(rows: rows, total: rows.count) }
        // A short, nonempty page identifies the end. An empty deep page can be past it.
        if rows.count < limit && (offset == 0 || !rows.isEmpty) {
            return Page(rows: rows, total: offset + rows.count)
        }
        let total = try Int.fetchOne(db, sql: "SELECT count(*) FROM notes WHERE \(clause)", arguments: arguments)!
        return Page(rows: rows, total: total)
    }

    private static func isPrintableASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { (32...126).contains($0) }
    }

    /// For the existing cloud seed/export contract only, never used by a screen.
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
