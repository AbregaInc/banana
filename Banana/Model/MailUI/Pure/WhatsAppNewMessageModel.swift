#if !BANANA_PUBLIC
import Foundation

struct WhatsAppRecipient: Identifiable, Hashable, Sendable {
    let jid: String
    let title: String
    let detail: String?
    let isGroup: Bool

    var id: String { jid }
}

enum WhatsAppNewMessage {
    static func jid(fromPhoneInput raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let body = trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
        var digits = ""
        digits.reserveCapacity(15)
        for scalar in body.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                digits.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "-" || scalar == "(" || scalar == ")" || scalar == "." || scalar == "\u{00A0}" {
                continue
            } else {
                return nil
            }
        }
        guard (7...15).contains(digits.count), digits.first != "0" else { return nil }
        return digits + "@s.whatsapp.net"
    }

    static func displayPhone(for jid: String) -> String? {
        guard jid.hasSuffix("@s.whatsapp.net") else { return nil }
        let digits = jid.dropLast("@s.whatsapp.net".count)
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
        return "+" + digits
    }

    static func mergeRecipients(
        chats: [WhatsAppRecipient],
        directory: [WhatsAppRecipient],
        contacts: [WhatsAppRecipient],
        ownerJID: String?
    ) -> [WhatsAppRecipient] {
        let excludedOwner = ownerJID.map(normalizedIdentity)
        var seen = Set<String>()
        var ordered: [WhatsAppRecipient] = []

        for chat in chats {
            let key = normalizedIdentity(chat.jid)
            if let excludedOwner, key == excludedOwner { continue }
            guard seen.insert(key).inserted else { continue }
            ordered.append(chat)
        }

        var extraByKey: [String: WhatsAppRecipient] = [:]
        for item in directory + contacts {
            let key = normalizedIdentity(item.jid)
            if let excludedOwner, key == excludedOwner { continue }
            if seen.contains(key) || extraByKey[key] != nil { continue }
            extraByKey[key] = item
        }

        let sortedExtras = extraByKey.values.sorted { lhs, rhs in
            let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.jid < rhs.jid
        }
        return ordered + sortedExtras
    }

    static func filter(_ recipients: [WhatsAppRecipient], query: String) -> [WhatsAppRecipient] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return recipients }
        let queryDigits = asciiDigits(in: trimmed)
        return recipients.filter { recipient in
            if recipient.title.localizedCaseInsensitiveContains(trimmed) { return true }
            if let detail = recipient.detail, detail.localizedCaseInsensitiveContains(trimmed) { return true }
            if queryDigits.count >= 3 {
                if asciiDigits(in: recipient.jid).contains(queryDigits) { return true }
                if let detail = recipient.detail, asciiDigits(in: detail).contains(queryDigits) { return true }
            }
            return false
        }
    }

    static func directPhoneRecipient(for query: String, existing: [WhatsAppRecipient]) -> WhatsAppRecipient? {
        guard let jid = jid(fromPhoneInput: query) else { return nil }
        let key = normalizedIdentity(jid)
        guard !existing.contains(where: { normalizedIdentity($0.jid) == key }) else { return nil }
        return WhatsAppRecipient(jid: jid, title: displayPhone(for: jid) ?? jid, detail: nil, isGroup: false)
    }

    private static func normalizedIdentity(_ jid: String) -> String {
        guard let colon = jid.firstIndex(of: ":"), let at = jid.lastIndex(of: "@"), colon < at,
              jid.hasSuffix("@s.whatsapp.net") || jid.hasSuffix("@lid") else { return jid }
        let device = jid[jid.index(after: colon)..<at]
        guard !device.isEmpty, device.allSatisfy(\.isNumber) else { return jid }
        return String(jid[..<colon]) + String(jid[at...])
    }

    private static func asciiDigits(in text: String) -> String {
        var digits = ""
        for scalar in text.unicodeScalars where scalar.value >= 48 && scalar.value <= 57 {
            digits.unicodeScalars.append(scalar)
        }
        return digits
    }
}
#endif
