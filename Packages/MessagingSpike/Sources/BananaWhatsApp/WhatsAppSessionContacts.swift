#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation
import SQLite3

enum WhatsAppDatabase {
    static func readOnlyURI(_ file: URL) -> String {
        let live = ["-wal", "-shm", "-journal"].contains { FileManager.default.fileExists(atPath: file.path + $0) }
        return file.absoluteString + (live ? "?mode=ro" : "?mode=ro&immutable=1")
    }
}

struct WhatsAppSessionContacts {
    struct Name: Equatable, Sendable {
        let text: String
        let rank: Int
    }

    static func query(count: Int) -> String {
        let slots = Array(repeating: "?", count: count).joined(separator: ",")
        return """
        SELECT their_jid, full_name, first_name, business_name, push_name
        FROM whatsmeow_contacts WHERE our_jid = (
            SELECT jid FROM whatsmeow_device WHERE jid = ? OR jid GLOB ? ORDER BY jid LIMIT 1
        ) AND their_jid IN (\(slots))
        """
    }

    static func read(database: URL, owner: String?, identities: Set<String>) -> [String: Name] {
        available(database: database, owner: owner, identities: identities) ?? [:]
    }

    static func available(database: URL, owner: String?, identities: Set<String>) -> [String: Name]? {
        guard !identities.isEmpty else { return [:] }
        guard let owner, let number = owner.split(separator: "@").first,
              owner == number + "@s.whatsapp.net", number.allSatisfy(\.isNumber) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(WhatsAppDatabase.readOnlyURI(database), &db, SQLITE_OPEN_URI | SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query(count: identities.count), -1, &statement, nil) == SQLITE_OK else { return nil }
        let arguments = [owner, number + ":[0-9]*@s.whatsapp.net"] + identities.sorted()
        for (i, value) in arguments.enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { return nil }
        }
        var result: [String: Name] = [:]
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { return nil }
            guard let jid = sqlite3_column_text(statement, 0) else { continue }
            for column in 1...4 {
                guard let raw = sqlite3_column_text(statement, Int32(column)),
                      let name = WhatsAppNames.human(String(cString: raw)) else { continue }
                result[String(cString: jid)] = Name(text: name, rank: column)
                break
            }
        }
    }
}
#endif
