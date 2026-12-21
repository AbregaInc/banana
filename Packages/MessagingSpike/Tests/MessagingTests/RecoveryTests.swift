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
                          ("COMMUNITY_LINK_SUB_GROUP", "Group linked to the community"),
                          ("COMMUNITY_LINK_SIBLING_GROUP", "Group linked to the community"),
                          ("COMMUNITY_UNLINK_SIBLING_GROUP", "Group unlinked from the community"),
                          ("COMMUNITY_PARTICIPANT_PROMOTE", "Community admin added"),
                          ("CAG_MASKED_THREAD_CREATED", "Community chat created"), ("CONTACT_INFO", "Contact information updated"),
                          ("INDIVIDUAL_CHANGE_NUMBER", "Phone number changed"),
                          ("CHANGE_LIMIT_SHARING", "Chat sharing settings changed"),
                          ("E2E_ENCRYPTED", "Messages are end-to-end encrypted"),
                          ("E2E_ENCRYPTED_NOW", "Messages are end-to-end encrypted"),
                          ("CHANGE_USERNAME", "Username changed"), ("PINNED_MESSAGE_IN_CHAT", "Message pinned")] {
        let message = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row("event","stub:" + kind)))
        #expect(message.BananaNotice == label)
    }
    for (kind, label) in [("invoiceMessage","Shared invoice"),("pollResultSnapshotMessage","Poll results"),
                          ("scheduledCallEditMessage","Scheduled call updated"),("requestPhoneNumberMessage","Phone number requested"),
                          ("protocolMessage:EPHEMERAL_SETTING","Disappearing-message timer changed")] {
        let raw = try JSONSerialization.data(withJSONObject: row("event",kind))
        let notice = try JSONDecoder().decode(WhatsAppText.self, from: raw)
        #expect(notice.BananaNotice == label)
        #expect(!notice.canInteract)
    }
    let history = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row("event","messageHistoryNotice")))
    #expect(history.BananaNotice == "Chat history update")
    let rows = [row("tag","protocolMessage:GROUP_MEMBER_LABEL_CHANGE"),row("security","protocolMessage:INITIAL_SECURITY_NOTIFICATION_SETTING_SYNC"),
                row("response","protocolMessage:PEER_DATA_OPERATION_REQUEST_RESPONSE_MESSAGE"),row("control","senderKeyDistributionMessage"),row("member","stub:GROUP_PARTICIPANT_LEAVE"),
                row("timer","protocolMessage:EPHEMERAL_SETTING"),row("delivered","senderKeyDistributionMessage",text:"Hello"),row("unknown","futurePayload")]
    let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":rows]])
    for _ in 0..<2 {
        let timeline = try WhatsAppInbox.timeline(data, in: "1@g.us", names: .init())
        #expect(timeline.messages.map(\.id) == ["unknown","delivered","timer","member"])
        #expect(timeline.messages.map(\.body) == ["Unsupported WhatsApp message","Hello","Disappearing-message timer changed","A member left the group"])
        #expect(try WhatsAppInbox.previews(data)["1@g.us"]?.text == "Unknown contact: Hello")
    }
    let tag = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: rows[0]))
    #expect(tag.isProtocolOnly && !tag.isInboundReadBoundary)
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
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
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
    try execute("banana-history.sqlite", "UPDATE history_classification SET kind='protocolMessage:GROUP_MEMBER_LABEL_CHANGE' WHERE id='two'")
    #expect(try rows(owner).last?.isProtocolOnly == true)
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

@Test func archivedPollUsesPerVoterSelectionsAndFoldsOnlyVerifiedVoteMessages() throws {
    let store = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    var db: OpaquePointer?
    try #require(sqlite3_open(store.appending(path: "wacli.db").path(percentEncoded: false), &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let sql = """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE group_participants(group_jid TEXT,user_jid TEXT,PRIMARY KEY(group_jid,user_jid));
    INSERT INTO group_participants VALUES('1@g.us','2@lid');
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    INSERT INTO message_locations VALUES('1@g.us','place',51,-1,'Meeting place','',0);
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    INSERT INTO polls VALUES('1@g.us','root','When?','["Today","Tomorrow"]',0);
    INSERT INTO poll_votes VALUES('1@g.us','root','2@lid','vote',1,'["Today","Tomorrow"]');
    INSERT INTO poll_votes VALUES('1@g.us','root','3@lid','retracted',2,'[]');
    INSERT INTO poll_votes VALUES('1@g.us','root','4@lid','partial',3,'{"selected":["Tomorrow"],"unknown_hashes":["unknown"]}');
    """
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    for query in [WhatsAppHistoryRepair.pollLookup, WhatsAppHistoryRepair.ballotLookup, WhatsAppHistoryRepair.voteLookup, WhatsAppHistoryRepair.locationLookup, WhatsAppHistoryRepair.participantLookup] {
        var plan: OpaquePointer?
        defer { sqlite3_finalize(plan) }
        try #require(sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN " + query, -1, &plan, nil) == SQLITE_OK)
        var details = [String]()
        while sqlite3_step(plan) == SQLITE_ROW { details.append(String(cString: sqlite3_column_text(plan, 3))) }
        #expect(details.contains { $0.contains("SEARCH") && $0.contains("INDEX") })
        #expect(!details.contains { $0.contains("SCAN") })
    }
    let repair = WhatsAppHistoryRepair(store: store)
    func row(_ id: String, _ text: String, kind: String = "") -> [String: Any] {
        ["ChatJID":"1@g.us","MsgID":id,"SenderJID":"2@lid","SenderName":"","FromMe":false,
         "Text":text,"DisplayText":text,"MediaType":"","Revoked":false,"DeletedForMe":false,"PayloadKind":kind]
    }
    func timeline(_ rows: [[String: Any]]) throws -> [WhatsAppText] {
        let data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":rows]])
        return try WhatsAppInbox.timeline(repair.withMessageDetails(data, names: .init()), in: "1@g.us", names: .init()).messages
    }
    #expect(repair.participantIDs(in: "1@g.us") == ["2@lid"])
    let place = row("place","").merging(["MediaType":"location"]) { _, new in new }
    #expect(try timeline([place]).first?.BananaLocation?.mapsURL?.host == "maps.apple.com")
    #expect(try timeline([place.merging(["PayloadKind":"viewOnce"]) { _, new in new }]).first?.BananaLocation == nil)
    try #require(sqlite3_exec(db,"INSERT INTO message_payload_purges VALUES('1@g.us','place')",nil,nil,nil) == SQLITE_OK)
    #expect(try timeline([place]).first?.BananaLocation == nil)
    let vote = row("vote","Poll vote"), root = row("root","Poll: When?")
    let rows = try timeline([vote, row("ordinary","Poll vote"), root])
    #expect(rows.map(\.id) == ["root","ordinary"])
    let poll = try #require(rows.first?.BananaPoll)
    #expect(poll.count(for: "Today") == 1 && poll.count(for: "Tomorrow") == 2)
    #expect(poll.limit == 0 && poll.incomplete)
    let updates = try timeline([vote, row("ordinary", "Poll vote"), row("retracted", "Poll vote")])
    let presented = WhatsAppInbox.chatItems(updates, names: .init())
    #expect(presented.filter { $0.message.BananaPollTarget == "root" }.count == 1)
    #expect(presented.contains { $0.id == "ordinary" })
    #expect(try timeline([vote]).first?.BananaPollTarget == "root")
    #expect(try timeline([vote]).first?.body == "Vote updated · When?")
    #expect(try timeline([row("missing","Poll vote",kind:"pollVote:other")]).first?.body == "Vote received · Original poll unavailable")
    #expect(try timeline([row("root","Poll: When?",kind:"viewOnce")]).first?.BananaPoll == nil)
    try #require(sqlite3_exec(db,"INSERT INTO message_payload_purges VALUES('1@g.us','vote')",nil,nil,nil) == SQLITE_OK)
    #expect(try timeline([root]).first?.BananaPoll?.count(for: "Today") == 0)
    #expect(try timeline([root.merging(["Revoked":true]) { _,new in new }]).first?.BananaPoll == nil)
}

@Test func activityTracksOnlyTheViewedConversationAndKnownStates() throws {
    func event(_ chat: String, state: String, media: String) throws -> WhatsAppSyncEvent {
        let data = try JSONSerialization.data(withJSONObject: ["event":"chat_presence","data":["chat_jid":chat,"sender_jid":"2@lid","state":state,"media":media]])
        return try JSONDecoder().decode(WhatsAppSyncEvent.self,from: data)
    }
    #expect(WhatsAppChatActivity(try event("1@g.us",state:"composing",media:"audio"),chat:"1@g.us")?.recording == true)
    #expect(WhatsAppChatActivity(try event("1@g.us",state:"paused",media:""),chat:"1@g.us")?.paused == true)
    #expect(WhatsAppChatActivity(try event("2@g.us",state:"composing",media:""),chat:"1@g.us") == nil)
    #expect(WhatsAppChatActivity(try event("1@g.us",state:"unknown",media:""),chat:"1@g.us") == nil)
}

@Test func checkpointedArchiveAndActiveWALBothShowScopedRoster() throws {
    let directory = URL.temporaryDirectory.appending(path: "QA # " + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "wacli.db")
    var db: OpaquePointer?
    try #require(sqlite3_open(file.path(percentEncoded: false),&db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let schema = "PRAGMA journal_mode=WAL;CREATE TABLE group_participants(group_jid TEXT,user_jid TEXT,PRIMARY KEY(group_jid,user_jid));INSERT INTO group_participants VALUES('1@g.us','2@lid');"
    try #require(sqlite3_exec(db,schema,nil,nil,nil) == SQLITE_OK)
    let repair = WhatsAppHistoryRepair(store: directory)
    #expect(!WhatsAppDatabase.readOnlyURI(file).contains("immutable"))
    #expect(repair.participantIDs(in: "1@g.us") == ["2@lid"])
    try #require(sqlite3_wal_checkpoint_v2(db,nil,SQLITE_CHECKPOINT_TRUNCATE,nil,nil) == SQLITE_OK)
    try #require(sqlite3_close(db) == SQLITE_OK)
    db = nil
    let snapshot = directory.appending(path: "checkpoint")
    try FileManager.default.createDirectory(at: snapshot,withIntermediateDirectories: false)
    let copied = snapshot.appending(path: "wacli.db")
    try FileManager.default.copyItem(at: file,to: copied)
    #expect(WhatsAppDatabase.readOnlyURI(copied).contains("immutable=1"))
    #expect(WhatsAppHistoryRepair(store: snapshot).participantIDs(in: "1@g.us") == ["2@lid"])
}

@Test func aBlankRecordIsRepairedWhenASourceKnowsItAndStaysOutOfTheTimelineOtherwise() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID": owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    try execute("ChatStorage.sqlite", """
      CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
      CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
      CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
      CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);
      INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us');
      INSERT INTO ZWAMESSAGE VALUES (1,'text',0,'Recovered',NULL);
      """)
    let warning = Data(#"{"event":"warning","data":{"code":"unhandled_message_payload","chat_jid":"1@g.us","msg_id":"typed","payload":"invoiceMessage"}}"#.utf8)
    #expect(repair.record(try JSONDecoder().decode(WhatsAppSyncEvent.self, from: warning)))
    try execute("banana-history.sqlite", "INSERT INTO history_classification VALUES ('1@g.us','text','desktop','desktopText')")
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"1@s.whatsapp.net"}}"#.utf8))
    for kind in [nil, "", "empty", "messageContextInfo"] as [String?] {
        func row(_ id: String) -> [String: Any] {
            var row: [String: Any] = ["ChatJID": "1@g.us", "MsgID": id, "FromMe": false, "SenderJID": owner, "SenderName": "",
                                      "Text": "", "DisplayText": "(message)", "MediaType": "", "Revoked": false, "DeletedForMe": false]
            row["PayloadKind"] = kind
            return row
        }
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row("unknown"), row("typed"), row("text")]]])
        var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: "1@g.us", limit: 75, anchor: nil)
        let timeline = try #require(try reader.update(data, names: names, repair: repair) { _, _ in true })
        #expect(timeline.messages.map(\.id) == ["text", "typed"])
        #expect(timeline.messages.map(\.body) == ["Recovered", "Shared invoice"])
        #expect(timeline.messages.map(\.FromMe) == [true, false])
        #expect(try WhatsAppInbox.previews(data, names: names).isEmpty)
    }
    var state = WhatsAppRecovery()
    let waiting = Data(#"{"event":"warning","data":{"code":"undecryptable_message","chat_jid":"1@g.us","msg_id":"unknown","recovery":"requested"}}"#.utf8)
    state.observe(try JSONDecoder().decode(WhatsAppSyncEvent.self, from: waiting), now: .now)
    let blank: [String: Any] = ["ChatJID": "1@g.us", "MsgID": "unknown", "FromMe": false, "SenderJID": owner, "SenderName": "",
                                "Text": "", "DisplayText": "(message)", "MediaType": "", "Revoked": false, "DeletedForMe": false]
    state.reconcile(try JSONDecoder().decode([WhatsAppText].self, from: JSONSerialization.data(withJSONObject: [blank])), names: names)
    #expect(state.notices.map(\.id) == ["unknown"])
}
