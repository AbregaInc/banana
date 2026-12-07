#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation

struct WhatsAppSyncEvent: Decodable {
    struct Payload: Decodable {
        let code, chat_jid, msg_id, recovery, unavailable_type, fail_mode: String?
    }
    let event: String
    let data: Payload?
}

struct WhatsAppRecovery: Equatable {
    struct Notice: Identifiable, Equatable {
        enum Kind { case waiting, unavailable, viewOnce }
        let chat: String
        let id: String
        let kind: Kind
        let observed: Date

        func label(online: Bool, now: Date) -> String {
            if kind == .viewOnce { return "Open this view-once message in WhatsApp on your phone" }
            if kind == .waiting && online && now.timeIntervalSince(observed) < 120 { return "Message still syncing…" }
            return "Content unavailable on this device"
        }
    }

    private(set) var notices = [Notice]()

    mutating func observe(_ event: WhatsAppSyncEvent, now: Date) {
        guard event.event == "warning", let data = event.data, data.code == "undecryptable_message",
              data.fail_mode != "hide", let chat = data.chat_jid, let id = data.msg_id, !id.isEmpty,
              ["@lid", "@s.whatsapp.net", "@g.us"].contains(where: chat.hasSuffix) else { return }
        let kind: Notice.Kind
        switch data.unavailable_type ?? "" {
        case "view_once": kind = .viewOnce
        case "": kind = data.recovery == "requested_if_possible" ? .waiting : .unavailable
        default: kind = .unavailable
        }
        if let index = notices.firstIndex(where: { $0.chat == chat && $0.id == id }) {
            guard notices[index].kind != kind else { return }
            notices.remove(at: index)
        }
        notices.append(Notice(chat: chat, id: id, kind: kind, observed: now))
        if notices.count > 256 { notices.removeFirst(notices.count - 256) }
    }

    mutating func reconcile(_ rows: [WhatsAppText], names: WhatsAppNames) {
        guard !notices.isEmpty else { return }
        let delivered = Dictionary(grouping: rows.filter { $0.content != nil || $0.DeletedForMe || !($0.ReactionToID ?? "").isEmpty },
                                   by: { names.key($0.ChatJID) }).mapValues { Set($0.map(\.id)) }
        notices.removeAll { delivered[names.key($0.chat)]?.contains($0.id) == true }
    }
}
#endif
