@testable import BananaWhatsApp
import Foundation
import SQLite3
import Testing

@Test func groupNamesUseVerifiedAlternateIdentityAndOnlyLinkedOwnersContacts() throws {
    let database = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: database) }
    let ids: Set<String> = ["101@s.whatsapp.net", "202@lid", "303@lid"]
    let owner = "100@s.whatsapp.net"
    #expect(WhatsAppSessionContacts.available(database: database, owner: owner, identities: ids) == nil)
    #expect(WhatsAppSessionContacts.read(database: database, owner: owner, identities: ids).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: database.path))
    var db: OpaquePointer?
    try #require(sqlite3_open(database.path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let schema = """
    CREATE TABLE whatsmeow_device(jid TEXT PRIMARY KEY);
    CREATE TABLE whatsmeow_contacts(our_jid TEXT, their_jid TEXT, full_name TEXT, first_name TEXT,
        push_name TEXT, business_name TEXT, PRIMARY KEY(our_jid, their_jid));
    INSERT INTO whatsmeow_device VALUES ('100:2@s.whatsapp.net'), ('999:1@s.whatsapp.net');
    INSERT INTO whatsmeow_contacts VALUES
        ('100:2@s.whatsapp.net','202@lid','+101','','Noor Haddad',''),
        ('999:1@s.whatsapp.net','303@lid','Other account','','','');
    """
    try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
    #expect(WhatsAppSessionContacts.available(database: database, owner: owner, identities: ["303@lid"]) == [:])
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let explain = "EXPLAIN QUERY PLAN " + WhatsAppSessionContacts.query(count: ids.count)
    try #require(sqlite3_prepare_v2(db, explain, -1, &statement, nil) == SQLITE_OK)
    var plan = [String]()
    while sqlite3_step(statement) == SQLITE_ROW { plan.append(String(cString: sqlite3_column_text(statement, 3))) }
    #expect(plan.contains { $0.contains("SEARCH whatsmeow_contacts") && $0.contains("our_jid=? AND their_jid=?") })
    let profiles = WhatsAppSessionContacts.read(database: database, owner: owner, identities: ids)
    #expect(Set(profiles.keys) == ["202@lid"])
    var directory = WhatsAppNames()
    let pairs = Data(#"{"success":true,"data":[{"input":"101@s.whatsapp.net","jid":"101@s.whatsapp.net","lid":"202@lid","resolved":true}]}"#.utf8)
    #expect(try directory.mergePairs(pairs) == ["101@s.whatsapp.net", "202@lid"])
    #expect(directory.portraitIdentities(for: "202:3@lid") == ["101@s.whatsapp.net", "202@lid"])
    #expect(directory.portraitIdentities(for: "303@lid") == ["303@lid"])
    directory.mergeProfiles(profiles)
    for id in ids.subtracting(["303@lid"]) { #expect(directory.person(id, suggested: "+101") == "Noor Haddad") }
    try directory.replaceContacts(Data(#"{"success":true,"data":[{"jid":"101@s.whatsapp.net","name":"","alias":"Saved contact","system_name":""}]}"#.utf8))
    directory.mergeProfiles(profiles)
    #expect(directory.person("202@lid", suggested: "") == "Saved contact")
}

@Test func aGroupHistoryPageCanSupplyAMissingNameWithoutReplacingANewerObservation() throws {
    func row(_ name: String) throws -> WhatsAppText {
        let fields: [String: Any] = ["ChatJID": "1@g.us", "MsgID": "msg", "SenderName": name, "SenderJID": "2@lid",
                                     "FromMe": false, "Revoked": false, "DeletedForMe": false, "DisplayText": "", "Text": "", "MediaType": ""]
        return try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    var directory = WhatsAppNames()
    directory.rememberSenders(try [row("+123"), row("Noor")], history: true)
    #expect(directory.person("2@lid", suggested: "+123") == "Noor")
    directory.rememberSenders(try [row("Older name")], history: true)
    #expect(directory.person("2@lid", suggested: "") == "Noor")
}
