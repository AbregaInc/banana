import Foundation
import LocalMessageDraft
import Testing

@Test func draftReadsOnlySelectedWhatsAppThreadInConversationOrder() throws {
    let rows = [("123@g.us", "Newest", false), ("456@g.us", "Other group", false),
                ("123@g.us", "Removed", true), ("123@g.us", "First", false)]
    let data = try JSONSerialization.data(withJSONObject: ["data": ["messages": rows.map { jid, text, deleted in
        ["ChatJID": jid, "Text": text, "SenderJID": "Sender", "FromMe": false,
         "Revoked": deleted, "DeletedForMe": false] as [String: Any]
    }]])
    let context = try DraftContext(source: .whatsApp, thread: "123@g.us", data: data)
    #expect(context.transcript == "Sender: First\nSender: Newest")
}

@Test func appleDraftUsesRecentTextAndExcludesDeletedMessages() throws {
    var rows = (1...13).map { ["text": String($0), "senderID": "Sender", "isSender": true] as [String: Any] }
    rows.append(["text": "Removed", "senderID": "Sender", "isDeleted": true])
    let data = try JSONSerialization.data(withJSONObject: ["items": rows])
    let context = try DraftContext(source: .iMessage, thread: "thread", data: data)
    #expect(context.transcript.split(separator: "\n").count == 12)
    #expect(context.transcript.hasPrefix("Me: 2\n"))
    #expect(context.transcript.hasSuffix("Me: 13"))
}
