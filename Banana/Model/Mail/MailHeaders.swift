#if !BANANA_PUBLIC
import Foundation

struct MessageHeaders: Equatable, Sendable {

    static let maxLines = 1_000
    static let maxBytes = 256 * 1_024
    static let maxValueBytes = 16 * 1_024

    static let namedHeaders: Set<String> = [
        "from", "sender", "to", "cc", "bcc", "reply-to", "subject", "date", "message-id",
        "in-reply-to", "references", "list-id", "list-unsubscribe", "list-unsubscribe-post", "dkim-signature",
        "content-type", "delivered-to", "auto-submitted", "precedence", "x-google-original-message-id",
        "x-banana-send-at", "x-banana-send-owner",
    ]

    struct Field: Equatable, Sendable {
        let name: String
        let value: String
        let wasCut: Bool
        fileprivate let key: String
    }

    private(set) var fields: [Field]

    private(set) var isComplete: Bool

    private(set) var fromHeaderCount: Int

    static let unread = MessageHeaders([], isComplete: false)

    init(_ pairs: [(String, String)], isComplete: Bool = true) {
        self.init(entries: pairs.map { ($0.0, $0.1, false) }, isComplete: isComplete)
    }

    init(payload: GmailPart?) {
        guard let list = payload?.headers else {
            self.init(entries: [], isComplete: false)
            return
        }
        var entries: [(String, String, Bool)] = []
        entries.reserveCapacity(list.count)
        var complete = true
        for header in list {
            guard let name = header.name, !name.isEmpty else { complete = false; continue }
            if header.value == nil { complete = false }
            entries.append((name, header.value ?? "", header.value == nil))
        }
        self.init(entries: entries, isComplete: complete)
    }

    private init(entries: [(String, String, Bool)], isComplete: Bool) {
        var kept: [Field] = []
        var complete = isComplete
        var bytes = 0
        var fromCount = 0
        var have = Set<String>()
        var stoppedAt: Int?

        for (index, entry) in entries.enumerated() {
            let (name, rawValue, unknown) = entry
            let nameBytes = name.utf8.count
            guard nameBytes > 0, nameBytes <= Self.maxValueBytes else { complete = false; continue }
            if kept.count >= Self.maxLines { stoppedAt = index; break }
            let (value, cut) = Self.cut(rawValue)
            if bytes + nameBytes + value.utf8.count > Self.maxBytes { stoppedAt = index; break }
            bytes += nameBytes + value.utf8.count
            let wasCut = cut || unknown
            if wasCut { complete = false }
            let key = Self.fold(name)
            if key == "from" { fromCount += 1 }
            if Self.namedHeaders.contains(key) { have.insert(key) }
            kept.append(Field(name: name, value: value, wasCut: wasCut, key: key))
        }

        if let stop = stoppedAt {
            complete = false
            for entry in entries[stop...] {
                let (name, rawValue, unknown) = entry
                guard name.utf8.count <= 32 else { continue }
                let key = Self.fold(name)
                if key == "from" { fromCount += 1 }
                guard Self.namedHeaders.contains(key), !have.contains(key) else { continue }
                have.insert(key)
                let (value, cut) = Self.cut(rawValue)
                kept.append(Field(name: name, value: value, wasCut: cut || unknown, key: key))
            }
        }

        fields = kept
        self.isComplete = complete
        fromHeaderCount = fromCount
    }

    var pairs: [(String, String)] { fields.map { ($0.name, $0.value) } }

    func value(_ name: String) -> String? {
        let key = Self.fold(name)
        return fields.first { $0.key == key }?.value
    }

    func field(_ name: String) -> Field? {
        let key = Self.fold(name)
        return fields.first { $0.key == key }
    }

    func values(_ name: String) -> [String] {
        let key = Self.fold(name)
        return fields.filter { $0.key == key }.map(\.value)
    }

    func contains(_ name: String) -> Bool {
        let key = Self.fold(name)
        return fields.contains { $0.key == key }
    }

    var parsedSender: MailAddress? {
        guard fromHeaderCount == 1 else { return nil }
        let from = fields.filter { $0.key == "from" }
        guard from.count == 1, !from[0].wasCut else { return nil }
        let list = MailAddressList.parse(from[0].value)
        guard list.isComplete, !list.hasGroup, list.items.count == 1,
              case .mailbox(let mailbox) = list.items[0] else { return nil }
        return mailbox
    }

    var isSenderAuthenticated: Bool {
        guard let mailbox = parsedSender else { return false }
        return MailAuthRules.dmarcAgrees(headers: self, with: mailbox.domain)
    }

    var sender: MailAddress? {
        guard let mailbox = parsedSender,
              MailAuthRules.dmarcAgrees(headers: self, with: mailbox.domain) else { return nil }
        return mailbox
    }

    func addresses(_ name: String) -> MailAddressList {
        let key = Self.fold(name)
        var items: [MailAddressList.Item] = []
        var complete = true
        var group = false
        for field in fields where field.key == key {
            let list = MailAddressList.parse(field.value, isComplete: !field.wasCut)
            items += list.items
            if !list.isComplete { complete = false }
            if list.hasGroup { group = true }
        }
        return MailAddressList(items: items, isComplete: complete, hasGroup: group)
    }

    var replyTo: MailAddressList { addresses("Reply-To") }
    var to: MailAddressList { addresses("To") }
    var cc: MailAddressList { addresses("Cc") }
    var bcc: MailAddressList { addresses("Bcc") }
    var deliveredTo: MailAddressList { addresses("Delivered-To") }

    static let maxFutureReceivedSkewMS: Int64 = 5 * 60 * 1_000

    private static let rfcMonths: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]
    private static let rfcWeekdays: Set<String> = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    private static let rfcZones: [String: Int] = [
        "ut": 0, "utc": 0, "gmt": 0, "z": 0,
        "edt": -240, "est": -300, "cdt": -300, "cst": -360,
        "mdt": -360, "mst": -420, "pdt": -420, "pst": -480,
    ]
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    var receivedDateMS: Int64? {
        guard let raw = value("Received"), let semi = raw.lastIndex(of: ";") else { return nil }
        return Self.parseRFC5322DateMS(String(raw[raw.index(after: semi)...]))
    }

    static func effectiveInternalDateMS(wireDate: Int64?, headers: MessageHeaders, nowMS: Int64? = nil) -> Int64? {
        if let received = headers.receivedDateMS,
           nowMS == nil || received <= nowMS! + maxFutureReceivedSkewMS {
            return wireDate.map { max($0, received) } ?? received
        }
        return wireDate
    }

    static func parseRFC5322DateMS(_ raw: String) -> Int64? {
        let stripped = stripRFCComments(raw)
        let normalized = stripped.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        var body = normalized
        if let first = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first {
            let head = first.trimmingCharacters(in: CharacterSet(charactersIn: ",")).lowercased()
            if rfcWeekdays.contains(head) {
                if first.hasSuffix(",") || body.contains(",") {
                    if let comma = body.firstIndex(of: ",") {
                        let after = body[body.index(after: comma)...].drop(while: \.isWhitespace)
                        if head == body[..<comma].trimmingCharacters(in: .whitespaces).lowercased() {
                            body = String(after)
                        }
                    }
                } else {
                    body = String(body.dropFirst(first.count).drop(while: \.isWhitespace))
                }
            }
        }
        let tokens = body.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard (4...5).contains(tokens.count) else { return nil }
        guard tokens[0].allSatisfy(\.isASCII), tokens[0].allSatisfy(\.isNumber),
              let day = Int(tokens[0]), (1...31).contains(day),
              let month = rfcMonths[tokens[1].lowercased()],
              tokens[2].allSatisfy(\.isASCII), tokens[2].allSatisfy(\.isNumber),
              [2, 4].contains(tokens[2].count),
              var year = Int(tokens[2]) else { return nil }
        if tokens[2].count == 2 { year += year < 50 ? 2000 : 1900 }
        guard year >= 1970 else { return nil }
        let clockParts = tokens[3].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(clockParts.count),
              clockParts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let hour = Int(clockParts[0]), (0...23).contains(hour),
              let minute = Int(clockParts[1]), (0...59).contains(minute) else { return nil }
        let rawSecond = clockParts.count == 3 ? (Int(clockParts[2]) ?? -1) : 0
        guard (0...60).contains(rawSecond) else { return nil }
        let second = rawSecond == 60 ? 59 : rawSecond
        var offsetMinutes = 0
        if tokens.count == 5 {
            let zone = tokens[4]
            if let first = zone.first, first == "+" || first == "-" {
                let digits = String(zone.dropFirst()).replacingOccurrences(of: ":", with: "")
                guard digits.count == 4, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
                      let zh = Int(digits.prefix(2)), (0...23).contains(zh),
                      let zm = Int(digits.suffix(2)), (0...59).contains(zm) else { return nil }
                offsetMinutes = (first == "-" ? -1 : 1) * (zh * 60 + zm)
            } else if let named = rfcZones[zone.lowercased()] {
                offsetMinutes = named
            } else {
                return nil
            }
        }
        let target = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = utcCalendar.date(from: target) else { return nil }
        let check = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard check.year == year, check.month == month, check.day == day,
              check.hour == hour, check.minute == minute, check.second == second else { return nil }
        let epochMS = Int64(date.timeIntervalSince1970.rounded()) * 1_000 - Int64(offsetMinutes) * 60_000
        return epochMS >= 0 ? epochMS : nil
    }

    private static func stripRFCComments(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        var depth = 0
        var escaped = false
        for ch in input {
            if escaped {
                escaped = false
                if depth == 0 { out.append(ch) }
                continue
            }
            if ch == "\\" && depth > 0 {
                escaped = true
                continue
            }
            if ch == "(" {
                if depth == 0 { out.append(" ") }
                depth += 1
                continue
            }
            if ch == ")" && depth > 0 {
                depth -= 1
                if depth == 0 { out.append(" ") }
                continue
            }
            if depth == 0 { out.append(ch) }
        }
        return out
    }

    func text(_ name: String) -> String? {
        value(name).map(MailHeaderText.unstructured)
    }

    var subject: String? { text("Subject") }

    static func fold(_ name: String) -> String {
        var needsFold = false
        for byte in name.utf8 where byte >= 0x41 && byte <= 0x5A { needsFold = true; break }
        guard needsFold else { return name }
        return String(decoding: name.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 },
                      as: UTF8.self)
    }

    private static func cut(_ value: String) -> (String, Bool) {
        guard value.utf8.count > maxValueBytes else { return (value, false) }
        var end = maxValueBytes
        let bytes = Array(value.utf8.prefix(maxValueBytes + 1))
        while end > 0, bytes[end] & 0xC0 == 0x80 { end -= 1 }
        return (String(decoding: bytes[..<end], as: UTF8.self), true)
    }
}

enum MailUnsubscribeRules {
    static func decide(headers: MessageHeaders) -> MailUnsubscribe? {
        let fields = headers.fields.filter { $0.name.lowercased() == "list-unsubscribe" }
        guard fields.count == 1, let field = fields.first, !field.wasCut else { return nil }
        let post = headers.fields.filter { MessageHeaders.fold($0.name) == "list-unsubscribe-post" }
        let list = headers.fields.filter { MessageHeaders.fold($0.name) == "list-id" }
        let domain: String?
        if post.count == 1, !post[0].wasCut, post[0].value.trimmingCharacters(in: .whitespacesAndNewlines) == "List-Unsubscribe=One-Click",
           list.count == 1, !list[0].wasCut, !list[0].value.isEmpty, let sender = headers.sender {
            domain = MailAuthRules.unsubscribeSigningDomain(headers: headers, fromDomain: sender.domain)
        } else { domain = nil }
        let parts = field.value.split(separator: "<", omittingEmptySubsequences: false).dropFirst()
        var secureLinks: [URL] = []
        for part in parts {
            guard let end = part.firstIndex(of: ">") else { continue }
            let raw = part[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.contains(where: { $0.isWhitespace || $0.isNewline }),
                  let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil,
                  let url = components.url else { continue }
            secureLinks.append(url)
        }
        guard let url = secureLinks.first else { return nil }
        if secureLinks.count == 1, let domain, let host = url.host?.lowercased(), url.fragment == nil,
           (url.port == nil || url.port == 443), host.split(separator: ".").last?.first?.isLetter == true,
           host == domain || host.hasSuffix("." + domain) {
            return .oneClick(url)
        }
        return .openPage(url)
    }
}

extension MessageHeaders {
    var isAutomaticallyDistributed: Bool? {
        func tokens(_ name: String) -> [String] {
            values(name).compactMap { $0.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        }
        if tokens("auto-submitted").contains(where: { !$0.isEmpty && $0 != "no" }) { return true }
        if !Set(tokens("precedence")).isDisjoint(with: ["bulk", "list", "junk"]) { return true }
        if contains("list-id") || contains("list-unsubscribe") { return true }
        return isComplete && fromHeaderCount == 1 ? false : nil
    }
}

#endif
