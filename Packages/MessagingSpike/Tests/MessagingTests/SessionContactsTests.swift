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
    #expect(!FileManager.default.fileExists(atPath: database.path(percentEncoded: false)))
    var db: OpaquePointer?
    try #require(sqlite3_open(database.path(percentEncoded: false), &db) == SQLITE_OK)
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

private func makeStore(session: String, archive: String) throws -> URL {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    for (file, schema) in [("session.db", session), ("wacli.db", archive)] {
        var db: OpaquePointer?
        try #require(sqlite3_open(store.appending(path: file).path(percentEncoded: false), &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
    }
    return store
}

private func plan(_ database: URL, _ sql: String) throws -> [String] {
    var db: OpaquePointer?
    try #require(sqlite3_open(database.path(percentEncoded: false), &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    try #require(sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil) == SQLITE_OK)
    var steps = [String]()
    while sqlite3_step(statement) == SQLITE_ROW { steps.append(String(cString: sqlite3_column_text(statement, 3))) }
    return steps
}

private let sessionFixture = """
CREATE TABLE whatsmeow_device(jid TEXT PRIMARY KEY);
CREATE TABLE whatsmeow_contacts(our_jid TEXT, their_jid TEXT, first_name TEXT, full_name TEXT,
    push_name TEXT, business_name TEXT, redacted_phone TEXT, PRIMARY KEY(our_jid, their_jid));
CREATE TABLE whatsmeow_lid_map(lid TEXT PRIMARY KEY, pn TEXT UNIQUE NOT NULL);
INSERT INTO whatsmeow_device VALUES ('100:2@s.whatsapp.net'), ('999:1@s.whatsapp.net');
INSERT INTO whatsmeow_lid_map VALUES ('305', '205');
INSERT INTO whatsmeow_contacts(our_jid, their_jid, first_name, full_name, push_name, business_name) VALUES
    ('100:2@s.whatsapp.net','201@s.whatsapp.net','','','Noor pushed',''),
    ('100:2@s.whatsapp.net','203@s.whatsapp.net','','Noor Haddad','noor online',''),
    ('100:2@s.whatsapp.net','204@s.whatsapp.net','','Session saved','',''),
    ('100:2@s.whatsapp.net','305@lid','','','Noor by linked identity',''),
    ('100:2@s.whatsapp.net','206@s.whatsapp.net','','','Pushed shop','Plan Example Shop'),
    ('999:1@s.whatsapp.net','207@s.whatsapp.net','','Other account','','');
"""

private let archiveFixture = """
CREATE TABLE contacts(jid TEXT PRIMARY KEY, phone TEXT, push_name TEXT, full_name TEXT, first_name TEXT,
    business_name TEXT, system_name TEXT, updated_at INTEGER NOT NULL);
INSERT INTO contacts(jid, push_name, full_name, first_name, business_name, updated_at) VALUES
    ('202@s.whatsapp.net','','','','Plan Bakery',1),
    ('203@s.whatsapp.net','noor online','','','',1),
    ('206@s.whatsapp.net','Pushed shop','','','',1),
    ('208@s.whatsapp.net','+208','','','',1);
"""

private let listing = Data(#"""
{"success":true,"data":[
{"jid":"202@s.whatsapp.net","name":"Plan Bakery","alias":"","system_name":""},
{"jid":"203@s.whatsapp.net","name":"noor online","alias":"","system_name":""},
{"jid":"204@s.whatsapp.net","name":"Session saved","alias":"Noor from school","system_name":""},
{"jid":"206@s.whatsapp.net","name":"Pushed shop","alias":"","system_name":""}]}
"""#.utf8)

@Test func aChatIsNamedFromThePushNameTheBusinessNameOrTheSavedNameTheStoresHold() throws {
    let store = try makeStore(session: sessionFixture, archive: archiveFixture)
    defer { try? FileManager.default.removeItem(at: store) }
    let owner = "100@s.whatsapp.net"
    let held = try #require(WhatsAppSessionContacts.directory(store: store, owner: owner))
    #expect(held["207@s.whatsapp.net"] == nil)
    #expect(held["208@s.whatsapp.net"] == nil)
    #expect(held["205@s.whatsapp.net"] == held["305@lid"])

    var directory = WhatsAppNames()
    try directory.replaceContacts(listing)
    directory.replaceStored(held)
    #expect(directory.person("201@s.whatsapp.net", suggested: "") == "Noor pushed")
    #expect(directory.person("202@s.whatsapp.net", suggested: "") == "Plan Bakery")
    #expect(directory.person("203@s.whatsapp.net", suggested: "") == "Noor Haddad")
    #expect(directory.person("204@s.whatsapp.net", suggested: "") == "Noor from school")
    #expect(directory.person("205@s.whatsapp.net", suggested: "") == "Noor by linked identity")
    #expect(directory.person("305@lid", suggested: "") == "Noor by linked identity")
    #expect(directory.person("206@s.whatsapp.net", suggested: "") == "Plan Example Shop")
    #expect(directory.person("207@s.whatsapp.net", suggested: "") == "+207")
    #expect(directory.person("208@s.whatsapp.net", suggested: "") == "+208")

    try directory.replaceContacts(listing)
    #expect(directory.person("201@s.whatsapp.net", suggested: "") == "Noor pushed")

    let shown = ["201@s.whatsapp.net", "205@s.whatsapp.net", "207@s.whatsapp.net"]
    let sent = directory.relayDirectory(including: shown).names
    #expect(sent["201@s.whatsapp.net"] == "Noor pushed")
    #expect(sent["205@s.whatsapp.net"] == "Noor by linked identity")
    #expect(sent["203@s.whatsapp.net"] == "Noor Haddad")
    #expect(sent["207@s.whatsapp.net"] == nil)
    #expect(directory.relayDirectory().names["201@s.whatsapp.net"] == nil)

    var phone = WhatsAppNames()
    phone.applyRelayDirectory(owner: owner, names: sent, groups: [:], aliases: [:])
    #expect(phone.person("201@s.whatsapp.net", suggested: "") == "Noor pushed")
}

@Test func theListingAloneStillNamesAContactWhenTheStoresCannotBeRead() throws {
    let missing = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    #expect(WhatsAppSessionContacts.directory(store: missing, owner: "100@s.whatsapp.net") == nil)
    var directory = WhatsAppNames()
    try directory.replaceContacts(listing)
    directory.replaceStored(nil)
    #expect(directory.person("203@s.whatsapp.net", suggested: "") == "noor online")
    directory.mergeProfiles(["203@s.whatsapp.net": .init(text: "Noor Haddad", rank: WhatsAppSessionContacts.Name.full)])
    #expect(directory.person("203@s.whatsapp.net", suggested: "") == "Noor Haddad")
    directory.mergeProfiles(["202@s.whatsapp.net": .init(text: "Bakery pushed", rank: WhatsAppSessionContacts.Name.push)])
    #expect(directory.person("202@s.whatsapp.net", suggested: "") == "Plan Bakery")
}

@Test func theStoreDirectoryReadsEachTableOnceWithoutSorting() throws {
    let store = try makeStore(session: sessionFixture, archive: archiveFixture)
    defer { try? FileManager.default.removeItem(at: store) }
    let linked = try plan(store.appending(path: "session.db"), WhatsAppSessionContacts.sessionDirectoryQuery)
    #expect(linked.contains { $0.contains("SEARCH whatsmeow_contacts") && $0.contains("our_jid=?") })
    #expect(!linked.contains { $0.contains("SCAN whatsmeow_contacts") })
    let map = try plan(store.appending(path: "session.db"), WhatsAppSessionContacts.identityMapQuery)
    #expect(map.count == 1 && map[0].hasPrefix("SCAN whatsmeow_lid_map"))
    let archived = try plan(store.appending(path: "wacli.db"), WhatsAppSessionContacts.archiveDirectoryQuery)
    #expect(archived == ["SCAN contacts"])
    #expect(!(linked + map + archived).contains { $0.contains("TEMP B-TREE") })
}

@Test func aRelayedChatKeepsTheResolvedTitleWhenItsStoredNameIsNotAName() {
    #expect(WhatsAppNames.suggestion(stored: "15550002222", resolved: "Noor Haddad") == "Noor Haddad")
    #expect(WhatsAppNames.suggestion(stored: "", resolved: "Noor Haddad") == "Noor Haddad")
    #expect(WhatsAppNames.suggestion(stored: "202@lid", resolved: "Noor Haddad") == "Noor Haddad")
    #expect(WhatsAppNames.suggestion(stored: "Noor", resolved: "Noor Haddad") == "Noor")
    #expect(WhatsAppNames.suggestion(stored: "15550002222", resolved: "+15550002222") == "15550002222")
    let chat = WhatsAppChat(jid: "15550002222@s.whatsapp.net", name: WhatsAppNames.suggestion(stored: "15550002222", resolved: "Noor Haddad"),
                            kind: "dm", last_message_ts: Date(), archived: false, unread: true)
    #expect(WhatsAppNames().title(chat) == "Noor Haddad")
}

@Test func aDirectoryReadThatMissedContactsOrGroupsIsRepeatedSoon() {
    let read = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(!WhatsAppNames.directoryIsDue(read: read, complete: true, now: read.addingTimeInterval(299)))
    #expect(WhatsAppNames.directoryIsDue(read: read, complete: true, now: read.addingTimeInterval(301)))
    #expect(!WhatsAppNames.directoryIsDue(read: read, complete: false, now: read.addingTimeInterval(9)))
    #expect(WhatsAppNames.directoryIsDue(read: read, complete: false, now: read.addingTimeInterval(11)))
    #expect(WhatsAppNames.directoryIsDue(read: .distantPast, complete: false, now: read))
}
