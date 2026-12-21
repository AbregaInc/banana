#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation
import SQLite3

enum WhatsAppDatabase {
    static func readOnlyURI(_ file: URL) -> String {
        let live = ["-wal", "-shm", "-journal"].contains { FileManager.default.fileExists(atPath: file.path(percentEncoded: false) + $0) }
        return file.absoluteString + (live ? "?mode=ro" : "?mode=ro&immutable=1")
    }

    static func rows(_ file: URL, _ sql: String, _ arguments: [String] = [], columns: Int) -> [[String?]]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(readOnlyURI(file), &db, SQLITE_OPEN_URI | SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (i, value) in arguments.enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { return nil }
        }
        var result: [[String?]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { return nil }
            result.append((0..<columns).map { column in
                sqlite3_column_text(statement, Int32(column)).map { String(cString: $0) }
            })
        }
    }
}

struct WhatsAppSessionContacts {
    struct Name: Equatable, Sendable {
        static let alias = 0, full = 1, first = 2, system = 3, listed = 4, business = 5, push = 6
        static let columnRanks = [full, first, business, push]

        let text: String
        let rank: Int

        static func better(_ held: Name?, _ offered: Name?) -> Name? {
            guard let offered else { return held }
            guard let held, held.rank <= offered.rank else { return offered }
            return held
        }

        static func best(_ columns: ArraySlice<String?>) -> Name? {
            for (raw, rank) in zip(columns, columnRanks) {
                if let text = WhatsAppNames.human(raw) { return Name(text: text, rank: rank) }
            }
            return nil
        }
    }

    private static let linkedDevice = "(SELECT jid FROM whatsmeow_device WHERE jid = ? OR jid GLOB ? ORDER BY jid LIMIT 1)"
    static let sessionDirectoryQuery = """
    SELECT their_jid, full_name, first_name, business_name, push_name
    FROM whatsmeow_contacts WHERE our_jid = \(linkedDevice)
    """
    static let identityMapQuery = "SELECT lid, pn FROM whatsmeow_lid_map"
    static let archiveDirectoryQuery = "SELECT jid, full_name, first_name, business_name, push_name FROM contacts"

    static func query(count: Int) -> String {
        let slots = Array(repeating: "?", count: count).joined(separator: ",")
        return sessionDirectoryQuery + " AND their_jid IN (\(slots))"
    }

    private static func deviceArguments(_ owner: String?) -> [String]? {
        guard let owner, let number = owner.split(separator: "@").first,
              owner == number + "@s.whatsapp.net", number.allSatisfy(\.isNumber) else { return nil }
        return [owner, number + ":[0-9]*@s.whatsapp.net"]
    }

    static func read(database: URL, owner: String?, identities: Set<String>) -> [String: Name] {
        available(database: database, owner: owner, identities: identities) ?? [:]
    }

    static func available(database: URL, owner: String?, identities: Set<String>) -> [String: Name]? {
        guard !identities.isEmpty else { return [:] }
        guard let device = deviceArguments(owner),
              let rows = WhatsAppDatabase.rows(database, query(count: identities.count), device + identities.sorted(), columns: 5) else { return nil }
        var result: [String: Name] = [:]
        for row in rows {
            guard let jid = row[0], let name = Name.best(row[1...]) else { continue }
            result[jid] = name
        }
        return result
    }

    static func directory(store: URL, owner: String?) -> [String: Name]? {
        let session = store.appending(path: "session.db")
        let archived = WhatsAppDatabase.rows(store.appending(path: "wacli.db"), archiveDirectoryQuery, columns: 5)
        let linked = deviceArguments(owner).flatMap { WhatsAppDatabase.rows(session, sessionDirectoryQuery, $0, columns: 5) }
        guard archived != nil || linked != nil else { return nil }
        var counterparts: [String: String] = [:]
        for row in WhatsAppDatabase.rows(session, identityMapQuery, columns: 2) ?? [] {
            guard let lid = row[0], let phone = row[1], !lid.isEmpty, !phone.isEmpty else { continue }
            counterparts[lid + "@lid"] = phone + "@s.whatsapp.net"
            counterparts[phone + "@s.whatsapp.net"] = lid + "@lid"
        }
        var result: [String: Name] = [:]
        for row in (linked ?? []) + (archived ?? []) {
            guard let raw = row[0], let name = Name.best(row[1...]) else { continue }
            let jid = WhatsAppNames.userIdentity(raw)
            result[jid] = Name.better(result[jid], name)
            if let other = counterparts[jid] { result[other] = Name.better(result[other], name) }
        }
        return result
    }
}
#endif
