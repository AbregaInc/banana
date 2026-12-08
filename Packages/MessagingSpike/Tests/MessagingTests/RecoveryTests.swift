@testable import BananaWhatsApp
import Foundation
import SQLite3
import Testing

@Test func syncWarningsHandleDuplicatesHiddenMessagesAndMatchingRedelivery() throws {
    let start = Date.now
    func warning(_ chat: String = "123@g.us", mode: String = "show", type: String = "") throws -> WhatsAppSyncEvent {
        let event: [String: Any] = ["event": "warning", "data": ["code": "undecryptable_message", "is_unavailable": true,
                "chat_jid": chat, "msg_id": "m", "recovery": "requested", "unavailable_type": type, "fail_mode": mode] as [String: Any]]
        return try JSONDecoder().decode(WhatsAppSyncEvent.self, from: JSONSerialization.data(withJSONObject: event))
    }
    var state = WhatsAppRecovery()
    state.observe(try warning(mode: "hide"), now: start)
    #expect(state.notices.isEmpty)
    state.observe(try warning(), now: start)
    state.observe(try warning(), now: start.addingTimeInterval(100))
    let notice = try #require(state.notices.first)
    #expect(state.notices.count == 1)
    #expect(notice.label(online: true, now: start) == "Message still syncing…")
    #expect(notice.label(online: true, now: start.addingTimeInterval(121)) == "Content unavailable on this device")
    #expect(notice.label(online: false, now: start) == "Content unavailable on this device")
    state.observe(try warning("456@g.us", type: "view_once"), now: start)
    let row: [String: Any] = ["ChatJID": "123@g.us", "MsgID": "m", "SenderName": "", "SenderJID": "",
        "FromMe": false, "Text": "Delivered", "DisplayText": "Delivered", "MediaType": "", "Revoked": false, "DeletedForMe": false]
    state.reconcile(try JSONDecoder().decode([WhatsAppText].self, from: JSONSerialization.data(withJSONObject: [row])), names: .init())
    #expect(state.notices.map(\.chat) == ["456@g.us"])
    #expect(state.notices.first?.label(online: true, now: start).contains("view-once") == true)
}

@Test func typedHistorySurvivesReplayAndRedeliveryWhileUnknownRecordsRemainVisible() throws {
    func row(_ id: String, _ kind: String, text: String = "") -> [String: Any] {
        ["ChatJID":"1@g.us","MsgID":id,"PayloadKind":kind,"Text":text,"DisplayText":text.isEmpty ? "(message)" : text,
         "SenderJID":"2@lid","SenderName":"","FromMe":false,"MediaType":"","DeletedForMe":false,"Revoked":false]
    }
    for (kind, label) in [("GROUP_PARTICIPANT_INVITE", "A member joined the group"),
                          ("GROUP_PARTICIPANT_ADD_REQUEST_JOIN", "A member joined the group"),
                          ("GROUP_PARTICIPANT_LINKED_GROUP_JOIN", "A member joined the group"),
                          ("GROUP_PARTICIPANT_CHANGE_NUMBER", "Phone number changed"),
                          ("INDIVIDUAL_CHANGE_NUMBER", "Phone number changed"),
                          ("CHANGE_LIMIT_SHARING", "Chat sharing settings changed"),
                          ("E2E_ENCRYPTED", "Messages are end-to-end encrypted"),
                          ("E2E_ENCRYPTED_NOW", "Messages are end-to-end encrypted"),
                          ("CHANGE_USERNAME", "Username changed"), ("PINNED_MESSAGE_IN_CHAT", "Message pinned")] {
        let message = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row("event","stub:" + kind)))
        #expect(message.BananaNotice == label)
    }
    let history = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row("event","messageHistoryNotice")))
    #expect(history.BananaNotice == "Chat history update")
    let rows = [row("control","senderKeyDistributionMessage"),row("member","stub:GROUP_PARTICIPANT_LEAVE"),
                row("delivered","senderKeyDistributionMessage",text:"Hello"),row("unknown","futurePayload")]
    let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":rows]])
    for _ in 0..<2 {
        let timeline = try WhatsAppInbox.timeline(data, in: "1@g.us", names: .init())
        #expect(timeline.messages.map(\.id) == ["unknown","delivered","member"])
        #expect(timeline.messages.map(\.body) == ["Unsupported WhatsApp message","Hello","A member left the group"])
        #expect(try WhatsAppInbox.previews(data)["1@g.us"] == "A member left the group")
    }
}

@Test func conditionalRecoveryIsNotAnAcknowledgedSync() throws {
    let data = Data(#"{"event":"warning","data":{"code":"undecryptable_message","chat_jid":"1@g.us","msg_id":"one","recovery":"requested_if_possible"}}"#.utf8)
    var state = WhatsAppRecovery()
    state.observe(try JSONDecoder().decode(WhatsAppSyncEvent.self, from: data), now: .now)
    #expect(state.notices.first?.label(online: true, now: .now) == "Content unavailable on this device")
}

@Test func repairProjectionUsesFreshContentFromVerifiedDesktopAndHonorsRestrictions() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID":owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(store.appending(path: name).path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    try execute("ChatStorage.sqlite", """
      CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
      CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
      CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
      CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);
      INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us');
      INSERT INTO ZWAMESSAGE VALUES (1,'one',0,'Recovered',NULL);
      """)
    let warning = Data(#"{"event":"warning","data":{"code":"unhandled_message_payload","chat_jid":"1@g.us","msg_id":"two","payload":"senderKeyDistributionMessage"}}"#.utf8)
    #expect(repair.record(try JSONDecoder().decode(WhatsAppSyncEvent.self, from: warning)))
    try execute("banana-history.sqlite", "INSERT INTO history_classification VALUES ('1@g.us','one','desktop','desktopText')")
    let row: [String: Any] = ["ChatJID":"1@g.us","MsgID":"one","FromMe":false,"SenderJID":"2@lid","SenderName":"",
                               "Text":"","DisplayText":"(message)","MediaType":"","Revoked":false,"DeletedForMe":false]
    let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":[row,row.merging(["MsgID":"two"]) { _, new in new }]]])
    func rows(_ ownerID: String) throws -> [WhatsAppText] {
        try WhatsAppInbox.records(repair.applying(to: data, owner: ownerID))
    }
    #expect(try rows(owner).map(\.body) == ["Recovered"])
    #expect(try rows(owner).map(\.id) == ["one"])
    try execute("banana-history.sqlite", "DELETE FROM history_classification WHERE id='two'")
    try execute("banana-history.sqlite", "INSERT INTO history_classification VALUES ('1@g.us','two','desktop','historyNotice')")
    #expect(try rows(owner).last?.BananaNotice == "Chat history update")
    try execute("banana-history.sqlite", "INSERT INTO history_classification VALUES ('1@g.us','two','appliedEdit','one')")
    #expect(try rows(owner).map(\.id) == ["one"])
    #expect(try rows("9@s.whatsapp.net").first?.content == nil)
    try execute("ChatStorage.sqlite", "UPDATE ZWAMESSAGE SET ZMESSAGETYPE=14")
    #expect(try rows(owner).first?.content == nil)
    let restriction = Data(#"{"event":"warning","data":{"code":"undecryptable_message","chat_jid":"1@g.us","msg_id":"one","unavailable_type":"view_once"}}"#.utf8)
    #expect(repair.record(try JSONDecoder().decode(WhatsAppSyncEvent.self, from: restriction)))
    try execute("ChatStorage.sqlite", "UPDATE ZWAMESSAGE SET ZMESSAGETYPE=0")
    #expect(try rows(owner).first?.BananaNotice?.contains("view-once") == true)
}

@Test func quotedSnapshotRespectsRestrictedOriginal() throws {
    let original: [String: Any] = ["ChatJID":"1@g.us","MsgID":"original","SenderJID":"2@lid","SenderName":"","FromMe":false,
        "MediaType":"","Text":"","DisplayText":"(message)","Revoked":false,"DeletedForMe":false,"PayloadKind":"viewOnce"]
    let reply = original.merging(["MsgID":"reply","PayloadKind":"","Text":"Reply","DisplayText":"> Earlier snapshot\nReply",
                                  "quoted_msg_id":"original"]) { _, new in new }
    let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":[reply,original]]])
    let timeline = try WhatsAppInbox.timeline(data, in: "1@g.us", names: .init())
    #expect(timeline.quotes["reply"]?.excerpt == "Open this view-once message in WhatsApp on your phone")
}
