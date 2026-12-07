@testable import BananaWhatsApp
import Foundation
import Testing

@Test func syncWarningsHandleDuplicatesHiddenMessagesAndMatchingRedelivery() throws {
    let start = Date.now
    func warning(_ chat: String = "123@g.us", mode: String = "show", type: String = "") throws -> WhatsAppSyncEvent {
        let event: [String: Any] = ["event": "warning", "data": ["code": "undecryptable_message", "is_unavailable": true,
                "chat_jid": chat, "msg_id": "m", "recovery": "requested_if_possible", "unavailable_type": type, "fail_mode": mode] as [String: Any]]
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
