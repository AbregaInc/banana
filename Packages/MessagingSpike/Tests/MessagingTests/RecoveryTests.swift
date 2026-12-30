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

@Test func batchedRepairQueriesUseIndexesWithoutTableScans() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    func open(_ name: String, _ setup: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
        let handle = try #require(db)
        try #require(sqlite3_exec(handle, setup, nil, nil, nil) == SQLITE_OK)
        return handle
    }
    func explain(_ db: OpaquePointer, _ sql: String) throws -> [String] {
        var plan: OpaquePointer?
        defer { sqlite3_finalize(plan) }
        try #require(sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN " + sql, -1, &plan, nil) == SQLITE_OK)
        var details = [String]()
        while sqlite3_step(plan) == SQLITE_ROW {
            details.append(String(cString: sqlite3_column_text(plan, 3)))
        }
        return details
    }
    let historyDB = try open("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    """)
    defer { sqlite3_close(historyDB) }
    let historyPlan = try explain(historyDB, WhatsAppHistoryRepair.classificationBatchLookup(count: 3))
    #expect(historyPlan.contains { $0.contains("SEARCH") && ($0.contains("INDEX") || $0.contains("PRIMARY KEY")) })
    #expect(!historyPlan.contains { $0.contains("SCAN") })

    let desktopDB = try open("ChatStorage.sqlite", """
    CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
    CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
    CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
    CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);
    """)
    defer { sqlite3_close(desktopDB) }
    let desktopPlan = try explain(desktopDB, WhatsAppHistoryRepair.desktopBatchLookup(count: 3))
    #expect(desktopPlan.contains { $0.contains("SEARCH") && $0.contains("INDEX") })
    #expect(!desktopPlan.contains { $0.contains("SCAN") })

    let archiveDB = try open("wacli.db", """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    """)
    defer { sqlite3_close(archiveDB) }
    for query in [
        WhatsAppHistoryRepair.locationBatchLookup(count: 3),
        WhatsAppHistoryRepair.pollBatchLookup(count: 3),
        WhatsAppHistoryRepair.ballotBatchLookup(count: 3),
        WhatsAppHistoryRepair.voteBatchLookup(count: 3)
    ] {
        let details = try explain(archiveDB, query)
        #expect(details.contains { $0.contains("SEARCH") && $0.contains("INDEX") })
        #expect(!details.contains { $0.contains("SCAN") })
    }
}

@Test func batchedRepairHandlesMultiChatAmbiguousDesktopDuplicatesMediaContainmentAndPrecedence() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    let mediaDir = store.appending(path: "Message/Media")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID": owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    try Data("img".utf8).write(to: mediaDir.appending(path: "photo.jpg"))
    try Data("stk".utf8).write(to: mediaDir.appending(path: "sticker.webp"))
    let outside = store.appending(path: "outside.jpg")
    try Data("secret".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: mediaDir.appending(path: "escape.jpg"), withDestinationURL: outside)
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
    INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us'),(2,'2@g.us');
    INSERT INTO ZWAMEDIAITEM VALUES (10,'Media/photo.jpg','Sunset'),(11,'Media/sticker.webp',''),(12,'Media/escape.jpg','Nope');
    INSERT INTO ZWAMESSAGE VALUES
      (1,'shared',0,'Chat 1 text',NULL),
      (2,'shared',0,'Chat 2 text',NULL),
      (1,'dup',0,'First',NULL),
      (1,'dup',0,'Second',NULL),
      (1,'photo',1,'',10),
      (2,'sticker',15,'',11),
      (1,'escape',1,'',12),
      (1,'restricted',0,'Should not show',NULL),
      (1,'payloadWins',0,'Desktop fallback',NULL);
    """)
    try execute("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    INSERT INTO history_classification VALUES
      ('1@g.us','shared','desktop','desktopText'),
      ('2@g.us','shared','desktop','desktopText'),
      ('1@g.us','dup','desktop','desktopText'),
      ('1@g.us','photo','desktop','desktopPhoto'),
      ('2@g.us','sticker','desktop','desktopSticker'),
      ('1@g.us','escape','desktop','desktopPhoto'),
      ('1@g.us','restricted','restriction','viewOnce'),
      ('1@g.us','restricted','desktop','desktopText'),
      ('1@g.us','hidden','restriction','hidden'),
      ('1@g.us','deleted','desktop','deleted'),
      ('1@g.us','edit','appliedEdit','shared'),
      ('1@g.us','group','desktop','group:rename'),
      ('1@g.us','notice','desktop','notice'),
      ('1@g.us','control','payload','senderKeyDistributionMessage'),
      ('1@g.us','payloadWins','payload','invoiceMessage'),
      ('1@g.us','payloadWins','desktop','desktopText');
    """)
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)
    func blank(_ chat: String, _ id: String, text: String = "") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": text, "DisplayText": text.isEmpty ? "(message)" : text, "MediaType": "", "Revoked": false, "DeletedForMe": false]
    }
    let noopData = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [blank("1@g.us", "plain", text: "Already present")]]])
    let noopMetrics = WhatsAppHistoryRepair.Metrics()
    #expect(repair.applying(to: noopData, owner: owner, metrics: noopMetrics) == noopData)
    #expect(noopMetrics.databaseOpens == 0 && noopMetrics.queries == 0 && noopMetrics.plistReads == 0)

    let pageRows: [[String: Any]] = [
        blank("1@g.us", "shared"),
        blank("2@g.us", "shared"),
        blank("1@g.us", "dup"),
        blank("1@g.us", "photo"),
        blank("2@g.us", "sticker"),
        blank("1@g.us", "escape"),
        blank("1@g.us", "restricted"),
        blank("1@g.us", "hidden"),
        blank("1@g.us", "deleted"),
        blank("1@g.us", "edit"),
        blank("1@g.us", "group"),
        blank("1@g.us", "notice"),
        blank("1@g.us", "control"),
        blank("1@g.us", "payloadWins")
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": pageRows]])
    let metrics = WhatsAppHistoryRepair.Metrics()
    let repaired = repair.applying(to: data, owner: owner, metrics: metrics)
    let records = try WhatsAppInbox.records(repaired)
    let byKey = Dictionary(uniqueKeysWithValues: records.map { ($0.ChatJID + "|" + $0.id, $0) })
    #expect(byKey["1@g.us|shared"]?.Text == "Chat 1 text")
    #expect(byKey["2@g.us|shared"]?.Text == "Chat 2 text")
    #expect(byKey["1@g.us|dup"]?.content == nil)
    #expect(byKey["1@g.us|photo"]?.MediaType == "image")
    #expect(byKey["1@g.us|photo"]?.MediaCaption == "Sunset")
    #expect(byKey["1@g.us|photo"]?.BananaMediaFile?.hasSuffix("photo.jpg") == true)
    #expect(byKey["2@g.us|sticker"]?.MediaType == "sticker")
    #expect(byKey["1@g.us|escape"]?.BananaMediaFile == nil)
    #expect(byKey["1@g.us|restricted"]?.BananaNotice?.contains("view-once") == true)
    #expect(byKey["1@g.us|hidden"] == nil)
    #expect(byKey["1@g.us|deleted"]?.Revoked == true)
    #expect(byKey["1@g.us|edit"] == nil)
    #expect(byKey["1@g.us|group"]?.BananaNotice == "Group update")
    #expect(byKey["1@g.us|notice"]?.BananaNotice == "WhatsApp notice")
    #expect(byKey["1@g.us|control"] == nil)
    #expect(byKey["1@g.us|payloadWins"]?.BananaNotice == "Shared invoice")
    #expect(metrics.databaseOpens == 2)
    #expect(metrics.plistReads == 1)
    #expect(metrics.mediaRootResolutions == 1)
    #expect(metrics.queries == 3)
}

@Test func batchedDetailsHandleMultiChatDeduplicatedUpdatesLatestVoterBallotsAndPurges() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    var db: OpaquePointer?
    try #require(sqlite3_open(store.appending(path: "wacli.db").path(percentEncoded: false), &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    try #require(sqlite3_exec(db, """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    INSERT INTO message_locations VALUES
      ('1@g.us','loc1',37.77,-122.41,'SF','',0),
      ('2@g.us','loc2',40.71,-74.00,'NYC','',1),
      ('1@g.us','locPurged',10.0,20.0,'Purged','',0);
    INSERT INTO message_payload_purges VALUES ('1@g.us','locPurged'),('2@g.us','purgedPoll');
    INSERT INTO polls VALUES
      ('1@g.us','p1','Lunch?','["Sushi","Tacos"]',1),
      ('2@g.us','offpage','Offpage?','["Yes","No"]',1),
      ('2@g.us','purgedPoll','Gone?','["A","B"]',1);
    INSERT INTO poll_votes VALUES
      ('1@g.us','p1','2@lid','vOld',10,'{"selected":["Sushi"],"unknown_hashes":["x"]}'),
      ('1@g.us','p1','2@s.whatsapp.net','vNew',20,'["Tacos"]'),
      ('2@g.us','offpage','3@lid','u1',1,'["Yes"]'),
      ('2@g.us','offpage','4@lid','u2',2,'["No"]'),
      ('2@g.us','offpage','5@lid','u3',3,'["Yes"]');
    """, nil, nil, nil) == SQLITE_OK)
    var names = WhatsAppNames()
    let pairs = try JSONSerialization.data(withJSONObject: ["success": true, "data": [["input": "2@lid", "lid": "2@lid", "jid": "2@s.whatsapp.net", "resolved": true]]])
    _ = try names.mergePairs(pairs)
    func row(_ chat: String, _ id: String, text: String = "", media: String = "", kind: String = "") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "SenderJID": "2@lid", "SenderName": "", "FromMe": false,
         "Text": text, "DisplayText": text, "MediaType": media, "Revoked": false, "DeletedForMe": false, "PayloadKind": kind]
    }
    let rows: [[String: Any]] = [
        row("1@g.us", "loc1", media: "location"),
        row("2@g.us", "loc2", media: "live_location"),
        row("1@g.us", "locPurged", media: "location"),
        row("1@g.us", "p1", text: "Poll: Lunch?"),
        row("2@g.us", "u1", text: "Poll vote"),
        row("2@g.us", "u2", text: "Poll vote"),
        row("2@g.us", "u3", text: "Poll vote", kind: "pollVote:offpage"),
        row("2@g.us", "u4", text: "Poll vote", kind: "pollVote:offpage"),
        row("2@g.us", "uPurged", text: "Poll vote", kind: "pollVote:purgedPoll")
    ]
    let repair = WhatsAppHistoryRepair(store: store)
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let metrics = WhatsAppHistoryRepair.Metrics()
    let updated = repair.withMessageDetails(data, names: names, metrics: metrics)
    let records = try WhatsAppInbox.records(updated)
    let byKey = Dictionary(uniqueKeysWithValues: records.map { ($0.ChatJID + "|" + $0.id, $0) })
    #expect(byKey["1@g.us|loc1"]?.BananaLocation?.name == "SF")
    #expect(byKey["2@g.us|loc2"]?.BananaLocation?.live == true)
    #expect(byKey["1@g.us|locPurged"]?.BananaLocation == nil)
    let poll = try #require(byKey["1@g.us|p1"]?.BananaPoll)
    #expect(poll.count(for: "Tacos") == 1 && poll.count(for: "Sushi") == 0)
    #expect(!poll.incomplete)
    for id in ["u1", "u2", "u3", "u4"] {
        #expect(byKey["2@g.us|" + id]?.BananaArchiveNotice == "Vote updated · Offpage?")
        #expect(byKey["2@g.us|" + id]?.BananaPollTarget == "offpage")
    }
    #expect(byKey["2@g.us|uPurged"]?.BananaArchiveNotice == "Vote received · Original poll unavailable")
    #expect(metrics.databaseOpens == 1)
    #expect(metrics.queries == 7)
}

@Test func batchedRepairSplitsAcrossChunkBoundaries() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let total = WhatsAppHistoryRepair.batchChunkSize + 5
    func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    let historyInserts = (0..<total).map { "('1@g.us','m\($0)','desktop','historyNotice')" }.joined(separator: ",")
    try execute("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    INSERT INTO history_classification VALUES \(historyInserts);
    """)
    let locationInserts = (0..<total).map { "('1@g.us','l\($0)',37.77,-122.41,'P\($0)','',0)" }.joined(separator: ",")
    try execute("wacli.db", """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    INSERT INTO message_locations VALUES \(locationInserts);
    """)
    let repair = WhatsAppHistoryRepair(store: store)
    let blankRows: [[String: Any]] = (0..<total).map { i in
        ["ChatJID": "1@g.us", "MsgID": "m\(i)", "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": "", "DisplayText": "(message)", "MediaType": "", "Revoked": false, "DeletedForMe": false]
    }
    let applyMetrics = WhatsAppHistoryRepair.Metrics()
    let applied = repair.applying(to: try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": blankRows]]), owner: nil, metrics: applyMetrics)
    let appliedRecords = try WhatsAppInbox.records(applied)
    #expect(appliedRecords.count == total)
    #expect(appliedRecords.allSatisfy { $0.PayloadKind == "messageHistoryNotice" })
    #expect(applyMetrics.databaseOpens == 1 && applyMetrics.queries == 2)

    let locationRows: [[String: Any]] = (0..<total).map { i in
        ["ChatJID": "1@g.us", "MsgID": "l\(i)", "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": "", "DisplayText": "", "MediaType": "location", "Revoked": false, "DeletedForMe": false]
    }
    let detailMetrics = WhatsAppHistoryRepair.Metrics()
    let detailed = repair.withMessageDetails(try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": locationRows]]), names: .init(), metrics: detailMetrics)
    let detailRecords = try WhatsAppInbox.records(detailed)
    #expect(detailRecords.count == total)
    #expect(detailRecords.allSatisfy { $0.BananaLocation != nil })
    #expect(detailMetrics.databaseOpens == 1 && detailMetrics.queries == 2)
}

@Test func benchmark250MessagePageAvoidsPerRowWaterfall() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    let mediaDir = store.appending(path: "Message/Media")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID": owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    try Data("photo".utf8).write(to: mediaDir.appending(path: "pic.jpg"))
    func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    var historyRows = [String]()
    var desktopRows = [String]()
    var locationRows = [String]()
    var pollRows = [String]()
    var ballotRows = [String]()
    var pageRows = [[String: Any]]()
    func baseRow(_ chat: String, _ id: String, text: String = "", display: String = "(message)", media: String = "", kind: String = "") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": text, "DisplayText": display, "MediaType": media, "Revoked": false, "DeletedForMe": false, "PayloadKind": kind]
    }
    for i in 0..<80 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let session = i % 2 == 0 ? 1 : 2
        let id = "d\(i)"
        if i < 60 {
            historyRows.append("('\(chat)','\(id)','desktop','desktopText')")
            desktopRows.append("(\(session),'\(id)',0,'Recovered \(i)',NULL)")
        } else {
            historyRows.append("('\(chat)','\(id)','desktop','desktopPhoto')")
            desktopRows.append("(\(session),'\(id)',1,'',10)")
        }
        pageRows.append(baseRow(chat, id))
    }
    for i in 0..<40 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "c\(i)"
        historyRows.append("('\(chat)','\(id)','desktop','notice')")
        pageRows.append(baseRow(chat, id))
    }
    for i in 0..<40 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "loc\(i)"
        locationRows.append("('\(chat)','\(id)',37.77,-122.41,'Place \(i)','',0)")
        pageRows.append(baseRow(chat, id, display: "", media: "location"))
    }
    for i in 0..<15 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "poll\(i)"
        pollRows.append("('\(chat)','\(id)','Q\(i)?','[\"A\",\"B\"]',1)")
        for v in 0..<3 {
            ballotRows.append("('\(chat)','\(id)','v\(v)@lid','pv\(i)_\(v)',\(v + 1),'[\"A\"]')")
        }
        pageRows.append(baseRow(chat, id, text: "Poll: Q\(i)?", display: "Poll: Q\(i)?"))
    }
    for i in 0..<3 {
        pollRows.append("('1@g.us','off\(i)','Off \(i)?','[\"X\",\"Y\"]',1)")
    }
    for i in 0..<15 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "pv\(i)_0"
        pageRows.append(baseRow(chat, id, text: "Poll vote", display: "Poll vote"))
    }
    for i in 0..<15 {
        let target = "off\(i % 3)"
        pageRows.append(baseRow("1@g.us", "uv\(i)", text: "Poll vote", display: "Poll vote", kind: "pollVote:\(target)"))
    }
    for i in 0..<45 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        pageRows.append(baseRow(chat, "plain\(i)", text: "Hello \(i)", display: "Hello \(i)"))
    }
    #expect(pageRows.count == 250)
    try execute("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    INSERT INTO history_classification VALUES \(historyRows.joined(separator: ","));
    """)
    try execute("ChatStorage.sqlite", """
    CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
    CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
    CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
    CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);
    INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us'),(2,'2@g.us');
    INSERT INTO ZWAMEDIAITEM VALUES (10,'Media/pic.jpg','Cap');
    INSERT INTO ZWAMESSAGE VALUES \(desktopRows.joined(separator: ","));
    """)
    try execute("wacli.db", """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    INSERT INTO message_locations VALUES \(locationRows.joined(separator: ","));
    INSERT INTO polls VALUES \(pollRows.joined(separator: ","));
    INSERT INTO poll_votes VALUES \(ballotRows.joined(separator: ","));
    """)
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": pageRows]])
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)
    let applyMetrics = WhatsAppHistoryRepair.Metrics()
    let detailMetrics = WhatsAppHistoryRepair.Metrics()
    var result = Data()
    let elapsed = ContinuousClock().measure {
        let applied = repair.applying(to: data, owner: owner, metrics: applyMetrics)
        result = repair.withMessageDetails(applied, names: .init(), metrics: detailMetrics)
    }
    let records = try WhatsAppInbox.records(result)
    #expect(records.count == 250)
    #expect(records.filter { $0.Text.hasPrefix("Recovered ") }.count == 60)
    #expect(records.filter { $0.BananaMediaFile?.hasSuffix("pic.jpg") == true }.count == 20)
    #expect(records.filter { $0.BananaLocation != nil }.count == 40)
    #expect(records.filter { $0.BananaPoll != nil }.count == 15)
    #expect(records.filter { $0.PayloadKind == "pollUpdateApplied" }.count == 15)
    #expect(records.filter { $0.BananaPollTarget?.hasPrefix("off") == true }.count == 15)
    #expect(applyMetrics.databaseOpens == 2)
    #expect(applyMetrics.plistReads == 1)
    #expect(applyMetrics.mediaRootResolutions == 1)
    #expect(applyMetrics.queries == 3)
    #expect(detailMetrics.databaseOpens == 1)
    #expect(detailMetrics.queries == 9)
    #expect(elapsed < .seconds(2))
}

@Test func typedRepairMatchesLegacyTwoPassDataPipelineAcrossAllSourcesAndMetrics() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    let mediaDir = store.appending(path: "Message/Media")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID": owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    try Data("img".utf8).write(to: mediaDir.appending(path: "photo.jpg"))
    try Data("stk".utf8).write(to: mediaDir.appending(path: "sticker.webp"))
    let outside = store.appending(path: "outside.jpg")
    try Data("secret".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: mediaDir.appending(path: "escape.jpg"), withDestinationURL: outside)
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
    INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us'),(2,'2@g.us');
    INSERT INTO ZWAMEDIAITEM VALUES (10,'Media/photo.jpg','Sunset'),(11,'Media/sticker.webp',''),(12,'Media/escape.jpg','Nope');
    INSERT INTO ZWAMESSAGE VALUES
      (1,'shared',0,'Chat 1 text',NULL),
      (2,'shared',0,'Chat 2 text',NULL),
      (1,'dup',0,'First',NULL),
      (1,'dup',0,'Second',NULL),
      (1,'photo',1,'',10),
      (2,'sticker',15,'',11),
      (1,'escape',1,'',12),
      (1,'restricted',0,'Should not show',NULL),
      (1,'payloadWins',0,'Desktop fallback',NULL);
    """)
    try execute("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    INSERT INTO history_classification VALUES
      ('1@g.us','shared','desktop','desktopText'),
      ('2@g.us','shared','desktop','desktopText'),
      ('1@g.us','dup','desktop','desktopText'),
      ('1@g.us','photo','desktop','desktopPhoto'),
      ('2@g.us','sticker','desktop','desktopSticker'),
      ('1@g.us','escape','desktop','desktopPhoto'),
      ('1@g.us','restricted','restriction','viewOnce'),
      ('1@g.us','restricted','desktop','desktopText'),
      ('1@g.us','hidden','restriction','hidden'),
      ('1@g.us','deleted','desktop','deleted'),
      ('1@g.us','edit','appliedEdit','shared'),
      ('1@g.us','group','desktop','group:rename'),
      ('1@g.us','history','desktop','historyNotice'),
      ('1@g.us','notice','desktop','notice'),
      ('1@g.us','control','payload','senderKeyDistributionMessage'),
      ('1@g.us','payloadWins','payload','invoiceMessage'),
      ('1@g.us','payloadWins','desktop','desktopText'),
      ('2@g.us','classifiedVote','payload','pollVote:offpage');
    """)
    try execute("wacli.db", """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    INSERT INTO message_locations VALUES
      ('1@g.us','loc1',37.77,-122.41,'SF','',0),
      ('2@g.us','loc2',40.71,-74.00,'NYC','',1),
      ('1@g.us','locPurged',10.0,20.0,'Purged','',0);
    INSERT INTO message_payload_purges VALUES ('1@g.us','locPurged'),('2@g.us','purgedPoll');
    INSERT INTO polls VALUES
      ('1@g.us','p1','Lunch?','["Sushi","Tacos"]',1),
      ('2@g.us','offpage','Offpage?','["Yes","No"]',1),
      ('2@g.us','purgedPoll','Gone?','["A","B"]',1);
    INSERT INTO poll_votes VALUES
      ('1@g.us','p1','2@lid','vOld',10,'{"selected":["Sushi"],"unknown_hashes":["x"]}'),
      ('1@g.us','p1','2@s.whatsapp.net','vNew',20,'["Tacos"]'),
      ('1@g.us','p1','3@lid','vShown',30,'["Sushi"]'),
      ('2@g.us','offpage','4@lid','u1',1,'["Yes"]');
    """)
    var names = WhatsAppNames()
    let pairs = try JSONSerialization.data(withJSONObject: ["success": true, "data": [["input": "2@lid", "lid": "2@lid", "jid": "2@s.whatsapp.net", "resolved": true]]])
    _ = try names.mergePairs(pairs)
    func row(_ chat: String, _ id: String, text: String = "", display: String = "(message)", media: String = "", kind: String = "") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": text, "DisplayText": display, "MediaType": media, "Revoked": false, "DeletedForMe": false, "PayloadKind": kind]
    }
    let pageRows: [[String: Any]] = [
        row("1@g.us", "shared"),
        row("2@g.us", "shared"),
        row("1@g.us", "dup"),
        row("1@g.us", "photo"),
        row("2@g.us", "sticker"),
        row("1@g.us", "escape"),
        row("1@g.us", "restricted"),
        row("1@g.us", "hidden"),
        row("1@g.us", "deleted"),
        row("1@g.us", "edit"),
        row("1@g.us", "group"),
        row("1@g.us", "history"),
        row("1@g.us", "notice"),
        row("1@g.us", "control"),
        row("1@g.us", "payloadWins"),
        row("2@g.us", "classifiedVote"),
        row("1@g.us", "loc1", display: "", media: "location"),
        row("2@g.us", "loc2", display: "", media: "live_location"),
        row("1@g.us", "locPurged", display: "", media: "location"),
        row("1@g.us", "p1", text: "Poll: Lunch?", display: "Poll: Lunch?"),
        row("1@g.us", "vShown", text: "Poll vote", display: "Poll vote"),
        row("2@g.us", "u1", text: "Poll vote", display: "Poll vote"),
        row("2@g.us", "uPurged", text: "Poll vote", display: "Poll vote", kind: "pollVote:purgedPoll"),
        row("1@g.us", "plain", text: "Hello", display: "Hello")
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": pageRows, "page": ["next_cursor": "cursor-2"]]])
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)

    let legacyApplyMetrics = WhatsAppHistoryRepair.Metrics()
    let legacyDetailMetrics = WhatsAppHistoryRepair.Metrics()
    let legacyApplied = repair.applying(to: data, owner: owner, metrics: legacyApplyMetrics)
    let legacyDetailed = repair.withMessageDetails(legacyApplied, names: names, metrics: legacyDetailMetrics)
    let legacyRecords = try WhatsAppInbox.records(legacyDetailed)

    let typedMetrics = WhatsAppHistoryRepair.Metrics()
    let decodedPage = try WhatsAppInbox.historyPage(data)
    let typedRecords = repair.repairing(decodedPage.records, owner: owner, names: names, metrics: typedMetrics)

    #expect(decodedPage.cursor == "cursor-2")
    #expect(typedRecords == legacyRecords)
    #expect(typedMetrics.databaseOpens == legacyApplyMetrics.databaseOpens + legacyDetailMetrics.databaseOpens)
    #expect(typedMetrics.queries == legacyApplyMetrics.queries + legacyDetailMetrics.queries)
    #expect(typedMetrics.plistReads == legacyApplyMetrics.plistReads + legacyDetailMetrics.plistReads)
    #expect(typedMetrics.mediaRootResolutions == legacyApplyMetrics.mediaRootResolutions + legacyDetailMetrics.mediaRootResolutions)

    let contextData = try JSONSerialization.data(withJSONObject: ["success": true, "data": [row("1@g.us", "p1", text: "Poll: Lunch?", display: "Poll: Lunch?")]])
    let contextRow = try WhatsAppInbox.contextMessage(contextData, chat: "1@g.us", message: "p1", names: names)
    let repairedContext = repair.repairing([contextRow], owner: owner, names: names)
    #expect(repairedContext.first?.BananaPoll?.question == "Lunch?")

    let plainData = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": [row("1@g.us", "plain", text: "Hello", display: "Hello")]]])
    let plainMetrics = WhatsAppHistoryRepair.Metrics()
    let plainPage = try WhatsAppInbox.historyPage(plainData)
    let repairedPlain = repair.repairing(plainPage.records, owner: owner, names: names, metrics: plainMetrics)
    #expect(repairedPlain == plainPage.records)
    #expect(plainMetrics.databaseOpens == 0 && plainMetrics.queries == 0 && plainMetrics.plistReads == 0 && plainMetrics.mediaRootResolutions == 0)
}

@Test func benchmarkTypedRepairOutperformsLegacyTwoPassOnMixedAndPlain250MessagePages() throws {
    let store = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: store) }
    let owner = "1@s.whatsapp.net"
    let prefs = store.appending(path: "Library/Preferences")
    let mediaDir = store.appending(path: "Message/Media")
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["OwnJabberID": owner], format: .binary, options: 0)
    try plist.write(to: prefs.appending(path: "group.net.whatsapp.WhatsApp.shared.plist"))
    try Data("photo".utf8).write(to: mediaDir.appending(path: "pic.jpg"))
    func execute(_ name: String, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(store.appending(path: name).path(percentEncoded: false), &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    var historyRows = [String]()
    var desktopRows = [String]()
    var locationRows = [String]()
    var pollRows = [String]()
    var ballotRows = [String]()
    var mixedRows = [[String: Any]]()
    func baseRow(_ chat: String, _ id: String, text: String = "", display: String = "(message)", media: String = "", kind: String = "") -> [String: Any] {
        ["ChatJID": chat, "MsgID": id, "FromMe": false, "SenderJID": "2@lid", "SenderName": "",
         "Text": text, "DisplayText": display, "MediaType": media, "Revoked": false, "DeletedForMe": false, "PayloadKind": kind]
    }
    for i in 0..<80 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let session = i % 2 == 0 ? 1 : 2
        let id = "d\(i)"
        if i < 60 {
            historyRows.append("('\(chat)','\(id)','desktop','desktopText')")
            desktopRows.append("(\(session),'\(id)',0,'Recovered \(i)',NULL)")
        } else {
            historyRows.append("('\(chat)','\(id)','desktop','desktopPhoto')")
            desktopRows.append("(\(session),'\(id)',1,'',10)")
        }
        mixedRows.append(baseRow(chat, id))
    }
    for i in 0..<40 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "c\(i)"
        historyRows.append("('\(chat)','\(id)','desktop','notice')")
        mixedRows.append(baseRow(chat, id))
    }
    for i in 0..<40 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "loc\(i)"
        locationRows.append("('\(chat)','\(id)',37.77,-122.41,'Place \(i)','',0)")
        mixedRows.append(baseRow(chat, id, display: "", media: "location"))
    }
    for i in 0..<15 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "poll\(i)"
        pollRows.append("('\(chat)','\(id)','Q\(i)?','[\"A\",\"B\"]',1)")
        for v in 0..<3 {
            ballotRows.append("('\(chat)','\(id)','v\(v)@lid','pv\(i)_\(v)',\(v + 1),'[\"A\"]')")
        }
        mixedRows.append(baseRow(chat, id, text: "Poll: Q\(i)?", display: "Poll: Q\(i)?"))
    }
    for i in 0..<3 {
        pollRows.append("('1@g.us','off\(i)','Off \(i)?','[\"X\",\"Y\"]',1)")
    }
    for i in 0..<15 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        let id = "pv\(i)_0"
        mixedRows.append(baseRow(chat, id, text: "Poll vote", display: "Poll vote"))
    }
    for i in 0..<15 {
        let target = "off\(i % 3)"
        mixedRows.append(baseRow("1@g.us", "uv\(i)", text: "Poll vote", display: "Poll vote", kind: "pollVote:\(target)"))
    }
    for i in 0..<45 {
        let chat = i % 2 == 0 ? "1@g.us" : "2@g.us"
        mixedRows.append(baseRow(chat, "plain\(i)", text: "Hello \(i)", display: "Hello \(i)"))
    }
    let plainRows: [[String: Any]] = (0..<250).map { i in
        baseRow(i % 2 == 0 ? "1@g.us" : "2@g.us", "text\(i)", text: "Plain message \(i)", display: "Plain message \(i)")
    }
    #expect(mixedRows.count == 250)
    #expect(plainRows.count == 250)
    try execute("banana-history.sqlite", """
    CREATE TABLE history_classification(chat TEXT NOT NULL,id TEXT NOT NULL,source TEXT NOT NULL,kind TEXT NOT NULL,PRIMARY KEY(chat,id,source)) WITHOUT ROWID;
    INSERT INTO history_classification VALUES \(historyRows.joined(separator: ","));
    """)
    try execute("ChatStorage.sqlite", """
    CREATE TABLE ZWACHATSESSION(Z_PK INTEGER PRIMARY KEY,ZCONTACTJID TEXT);
    CREATE TABLE ZWAMESSAGE(ZCHATSESSION INTEGER,ZSTANZAID TEXT,ZMESSAGETYPE INTEGER,ZTEXT TEXT,ZMEDIAITEM INTEGER);
    CREATE INDEX stanza ON ZWAMESSAGE(ZSTANZAID);
    CREATE TABLE ZWAMEDIAITEM(Z_PK INTEGER PRIMARY KEY,ZMEDIALOCALPATH TEXT,ZTITLE TEXT);
    INSERT INTO ZWACHATSESSION VALUES (1,'1@g.us'),(2,'2@g.us');
    INSERT INTO ZWAMEDIAITEM VALUES (10,'Media/pic.jpg','Cap');
    INSERT INTO ZWAMESSAGE VALUES \(desktopRows.joined(separator: ","));
    """)
    try execute("wacli.db", """
    CREATE TABLE message_payload_purges(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE message_locations(chat_jid TEXT,msg_id TEXT,latitude REAL,longitude REAL,name TEXT,address TEXT,is_live INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE polls(chat_jid TEXT,msg_id TEXT,question TEXT,options_json TEXT,selectable_count INTEGER,PRIMARY KEY(chat_jid,msg_id));
    CREATE TABLE poll_votes(chat_jid TEXT,poll_msg_id TEXT,voter_jid TEXT,vote_msg_id TEXT,ts INTEGER,selected_options_json TEXT,PRIMARY KEY(chat_jid,poll_msg_id,voter_jid));
    CREATE INDEX idx_banana_vote_message ON poll_votes(chat_jid,vote_msg_id);
    INSERT INTO message_locations VALUES \(locationRows.joined(separator: ","));
    INSERT INTO polls VALUES \(pollRows.joined(separator: ","));
    INSERT INTO poll_votes VALUES \(ballotRows.joined(separator: ","));
    """)
    let mixedData = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": mixedRows]])
    let plainData = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": plainRows]])
    let repair = WhatsAppHistoryRepair(store: store, desktop: store)
    let names = WhatsAppNames()
    let iterations = 15

    var legacyMixed = [WhatsAppText]()
    var typedMixed = [WhatsAppText]()
    let legacyMixedElapsed = try ContinuousClock().measure {
        for _ in 0..<iterations {
            let applied = repair.applying(to: mixedData, owner: owner)
            let detailed = repair.withMessageDetails(applied, names: names)
            legacyMixed = try WhatsAppInbox.records(detailed)
        }
    }
    let typedMixedElapsed = try ContinuousClock().measure {
        for _ in 0..<iterations {
            let page = try WhatsAppInbox.historyPage(mixedData)
            typedMixed = repair.repairing(page.records, owner: owner, names: names)
        }
    }
    #expect(typedMixed == legacyMixed)
    #expect(typedMixedElapsed < legacyMixedElapsed)

    var legacyPlain = [WhatsAppText]()
    var typedPlain = [WhatsAppText]()
    let plainMetrics = WhatsAppHistoryRepair.Metrics()
    let legacyPlainElapsed = try ContinuousClock().measure {
        for _ in 0..<iterations {
            let applied = repair.applying(to: plainData, owner: owner)
            let detailed = repair.withMessageDetails(applied, names: names)
            legacyPlain = try WhatsAppInbox.records(detailed)
        }
    }
    let typedPlainElapsed = try ContinuousClock().measure {
        for _ in 0..<iterations {
            let page = try WhatsAppInbox.historyPage(plainData)
            typedPlain = repair.repairing(page.records, owner: owner, names: names, metrics: plainMetrics)
        }
    }
    #expect(typedPlain == legacyPlain)
    #expect(plainMetrics.databaseOpens == 0 && plainMetrics.queries == 0)
    #expect(typedPlainElapsed < legacyPlainElapsed)
}
