import BananaWhatsApp
import Foundation
import Testing

@Test func inboxIncludesDirectAndGroupChats() throws {
    let rows = [("group", false), ("dm", false), ("group", true), ("newsletter", false)].enumerated().map { index, chat in
        ["jid": String(index), "name": "", "kind": chat.0, "archived": chat.1,
         "last_message_ts": "2026-12-01T12:00:00Z", "unread": false] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": rows])
    let chats = try WhatsAppInbox.chats(data)
    #expect(chats.map(\.title) == ["0", "1"])
    #expect(try WhatsAppInbox.chats(Data(#"{"success":true,"data":null}"#.utf8)).isEmpty)
}

@Test func transcriptIsOrderedAndScoped() throws {
    let rows = ["new", "deleted", "foreign", "old"].map {
        ["ChatJID": $0 == "foreign" ? "other" : "selected", "MsgID": $0, "SenderName": "",
         "SenderJID": "sender", "FromMe": false, "Text": $0, "DisplayText": "", "MediaType": "",
         "DeletedForMe": $0 == "deleted", "Revoked": $0 == "old"] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let texts = try WhatsAppInbox.messages(data, in: "selected")
    #expect(texts.map(\.body) == ["Message deleted", "new"])
}

@Test func replyRequiresProviderAcknowledgementForExactThread() throws {
    for (sent, destination, id, accepted) in [(true, "group", "msg", true), (true, "other", "msg", false),
                                               (true, "group", "", false), (false, "group", "msg", false)] {
        let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["sent": sent, "to": destination, "id": id]])
        #expect(try WhatsAppInbox.accepted(data, in: "group") == accepted)
    }
}

@Test func longContainerPathsRetainTheSameStoreWithinUnixSocketLimit() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let directory = root.appending(path: String(repeating: "a", count: 110))
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try WhatsAppModule.socketStore(directory)
    #expect(store.appending(path: ".send.sock").path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path))
    try Data("fixture".utf8).write(to: store.appending(path: "marker"))
    #expect(try Data(contentsOf: directory.appending(path: "marker")) == Data("fixture".utf8))
}

@Test func previewsKeepTheNewestVisibleMessagePerChat() throws {
    let rows = [("first", "removed", true), ("first", "latest", false), ("second", "hello", false), ("first", "older", false)]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": [
        "messages": rows.map { chat, body, deleted in
            ["ChatJID": chat, "MsgID": body, "SenderName": "Noor", "SenderJID": "sender", "FromMe": false,
             "Text": body, "DisplayText": "", "MediaType": "", "DeletedForMe": deleted, "Revoked": false] as [String: Any]
        }, "page": ["next_cursor": "next"]
    ]])
    #expect(try WhatsAppInbox.previews(data) == ["first": "Noor: latest", "second": "Noor: hello"])
    #expect(try WhatsAppInbox.cursor(data) == "next")
}

@MainActor @Test func uncertainSendSurvivesReopenAndNewerDraftSurvivesAcknowledgement() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reply = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)
    defaults.set("Original", forKey: reply.draftKey)
    #expect(reply.begin())
    let restored = WhatsAppReply(account: "one", jid: "123@g.us", defaults: defaults)
    #expect(!restored.begin())
    #expect(defaults.string(forKey: restored.draftKey) == "Original")
    #expect(WhatsAppReply(account: "two", jid: "123@g.us", defaults: defaults).begin())
    defaults.set("Revision", forKey: reply.draftKey)
    #expect(!restored.accepted(text: "Original"))
    #expect(defaults.string(forKey: reply.draftKey) == "Revision")
    #expect(reply.begin())
    #expect(reply.accepted(text: "Revision"))
    #expect(defaults.object(forKey: reply.draftKey) == nil)
}

@Test func accountFilterDistinguishesAllMailFromMixedMessages() {
    for linked in [true, false] {
        #expect(MessagesAccountScope.email.showsMailList(whatsAppLinked: linked))
        #expect(!MessagesAccountScope.whatsApp.showsMailList(whatsAppLinked: linked))
    }
    #expect(!MessagesAccountScope.all.showsMailList(whatsAppLinked: true))
    #expect(MessagesAccountScope.all.showsMailList(whatsAppLinked: false))
    #expect(MessagesAccountScope.email.title(email: nil) == "All Mail")
    #expect(MessagesAccountScope.email.title(email: "Work") == "Work")
    #expect(MessagesAccountScope.all.title(email: "Work") == "All accounts")
    #expect(MessagesAccountScope.whatsApp.title(email: "Work") == "WhatsApp")
}
