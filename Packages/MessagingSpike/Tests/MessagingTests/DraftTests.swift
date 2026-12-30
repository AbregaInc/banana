import Foundation
import LocalMessageDraft
import BananaWhatsApp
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


@Test func draftAttributesGroupTextToItsParticipantDespiteTheReportedOutgoingFlag() throws {
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"123@s.whatsapp.net"}}"#.utf8))
    let data = Data(#"{"data":{"messages":[{"ChatJID":"1@g.us","SenderJID":"456@s.whatsapp.net","FromMe":true,"Text":"Hello","Revoked":false,"DeletedForMe":false}]}}"#.utf8)
    #expect(try DraftContext(source: .whatsApp, thread: "1@g.us", data: data, names: names).transcript == "456@s.whatsapp.net: Hello")
}

@Test func typedDraftMatchesDecodedWhatsAppDataTranscript() throws {
    var names = WhatsAppNames()
    try names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"123@s.whatsapp.net"}}"#.utf8))
    let rows: [[String: Any]] = [
        ["ChatJID": "1@g.us", "MsgID": "m1", "SenderName": "", "SenderJID": "456@s.whatsapp.net", "FromMe": true, "Text": "Newest", "DisplayText": "Newest", "MediaType": "", "Revoked": false, "DeletedForMe": false],
        ["ChatJID": "1@g.us", "MsgID": "m2", "SenderName": "", "SenderJID": "456@s.whatsapp.net", "FromMe": false, "Text": "Hidden", "DisplayText": "Hidden", "MediaType": "", "Revoked": false, "DeletedForMe": false, "PayloadKind": "viewOnce"],
        ["ChatJID": "2@g.us", "MsgID": "m3", "SenderName": "", "SenderJID": "456@s.whatsapp.net", "FromMe": false, "Text": "Other", "DisplayText": "Other", "MediaType": "", "Revoked": false, "DeletedForMe": false],
        ["ChatJID": "1@g.us", "MsgID": "m4", "SenderName": "", "SenderJID": "123@s.whatsapp.net", "FromMe": true, "Text": "First", "DisplayText": "First", "MediaType": "", "Revoked": false, "DeletedForMe": false]
    ]
    let data = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
    let fromData = try DraftContext(source: .whatsApp, thread: "1@g.us", data: data, names: names)
    let fromRecords = try DraftContext(thread: "1@g.us", records: WhatsAppInbox.historyPage(data).records, names: names)
    #expect(fromRecords.transcript == fromData.transcript)
    #expect(fromRecords.transcript == "Me: First\n456@s.whatsapp.net: Newest")
}
