#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation

public enum WhatsAppDeviceLabel {
    public static func make(_ deviceName: String?) -> String {
        let name = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Banana" : "Banana - " + name
    }
}

public struct WhatsAppMention: Codable, Equatable, Sendable {
    public let range: NSRange
    public let jid: String
    public let name: String
    public var phone: String? {
        guard jid.hasSuffix("@s.whatsapp.net"), let digits = jid.split(separator: "@").first,
              !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains(String($0)) }) else { return nil }
        return "+" + digits
    }
}

extension WhatsAppMention {
    public static func afterEditing(_ old: String, to new: String, mentions: [Self]) -> [Self] {
        guard !mentions.isEmpty else { return [] }
        let left = old as NSString, right = new as NSString
        var prefix = 0
        while prefix < min(left.length, right.length), left.character(at: prefix) == right.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < min(left.length, right.length) - prefix,
              left.character(at: left.length - suffix - 1) == right.character(at: right.length - suffix - 1) { suffix += 1 }
        return mentions.compactMap { item in
            var range = item.range
            if range.location >= left.length - suffix { range.location += right.length - left.length }
            else if NSMaxRange(range) > prefix { return nil }
            guard range.location >= 0, NSMaxRange(range) <= right.length,
                  right.substring(with: range) == "@" + item.name else { return nil }
            return Self(range: range, jid: item.jid, name: item.name)
        }
    }

    public static func outgoing(_ text: String, mentions: [Self]) -> (String, [String]) {
        let result = NSMutableString(string: text)
        var jids = Set<String>()
        var boundary = result.length
        for item in mentions.sorted(by: { $0.range.location > $1.range.location }) {
            guard item.range.location >= 0, item.range.location <= boundary, item.range.length <= boundary - item.range.location,
                  result.substring(with: item.range) == "@" + item.name,
                  let number = item.jid.split(separator: "@").first, number.allSatisfy(\.isNumber) else { continue }
            result.replaceCharacters(in: item.range, with: "@" + number)
            boundary = item.range.location
            jids.insert(item.jid)
        }
        return (String(result), jids.sorted())
    }
}

public struct WhatsAppNames: Equatable, Sendable {
    public init() {}
    private var names: [String: String] = [:]
    private var profiles: [String: WhatsAppSessionContacts.Name] = [:]
    private var senderNames: [String: String] = [:]
    private var groups: [String: String] = [:]
    public private(set) var linkedJID: String?
    private var canonical: [String: String] = [:]
    private var portraitAliases: [String: String] = [:]

    private struct Contact: Decodable { let jid, name, alias, system_name: String }
    private struct Pair: Decodable { let input: String; let jid, lid, name: String?; let resolved: Bool }
    private struct Result<Row: Decodable>: Decodable { let success: Bool; let data: [Row]? }

    public mutating func replaceContacts(_ data: Data) throws {
        let result = try JSONDecoder().decode(Result<Contact>.self, from: data)
        guard result.success else { throw WhatsAppInbox.Failure.invalidResponse }
        profiles.removeAll(keepingCapacity: true)
        names.removeAll(keepingCapacity: true)
        for row in result.data ?? [] {
            names[row.jid] = [row.alias, row.system_name, row.name].compactMap(Self.human).first
        }
    }

    public mutating func setLinkedAccount(_ data: Data) throws {
        struct Status: Decodable { let linked_jid: String? }
        struct Response: Decodable { let success: Bool; let data: Status? }
        let result = try JSONDecoder().decode(Response.self, from: data)
        if result.success { linkedJID = result.data?.linked_jid.map(Self.userIdentity) }
    }

    public mutating func replaceGroups(_ data: Data) throws {
        struct Group: Decodable { let JID, Name: String }
        let result = try JSONDecoder().decode(Result<Group>.self, from: data)
        guard result.success else { throw WhatsAppInbox.Failure.invalidResponse }
        groups.removeAll(keepingCapacity: true)
        for group in result.data ?? [] { groups[group.JID] = Self.human(group.Name) }
    }

    @discardableResult
    public mutating func mergePairs(_ data: Data) throws -> Set<String> {
        let result = try JSONDecoder().decode(Result<Pair>.self, from: data)
        guard result.success else { throw WhatsAppInbox.Failure.invalidResponse }
        var verified = Set<String>()
        for row in result.data ?? [] where row.resolved {
            guard let jid = row.jid, let lid = row.lid else { continue }
            verified.formUnion([lid, jid])
            if let previous = canonical[lid], portraitAliases[previous] == lid { portraitAliases[previous] = nil }
            canonical[lid] = jid
            portraitAliases[jid] = lid
            if senderNames[jid] == nil { senderNames[jid] = senderNames[lid] }
            if names[jid] == nil { names[jid] = names[lid] ?? Self.human(row.name) }
        }
        return verified
    }

    mutating func mergeProfiles(_ values: [String: WhatsAppSessionContacts.Name]) {
        for jid in values.keys.sorted() {
            guard let value = values[jid] else { continue }
            let id = key(jid)
            if let existing = profiles[id], existing.rank < value.rank { continue }
            profiles[id] = value
        }
    }

    public mutating func rememberSenders(_ rows: [WhatsAppText], history: Bool = false) {
        let previouslyKnown = history ? senderNames : [:]
        for row in rows.reversed() where !isOutgoing(chat: row.ChatJID, sender: row.SenderJID, reported: row.FromMe) && !row.SenderJID.isEmpty {
            if previouslyKnown[key(row.SenderJID)] == nil, let name = Self.human(row.SenderName) {
                senderNames[key(row.SenderJID)] = name
            }
        }
    }

    private static let mentionPattern = try! NSRegularExpression(pattern: #"(?s)`{3}.*?`{3}|`[^`\n]*`|(?:[a-z][a-z0-9+.-]*://|www\.)[^\s<>]+|(?<![\w@/+%=.-])@([0-9]+)(?![\w@/])"#, options: .caseInsensitive)

    static func mentions(in text: String) -> [(NSRange, String)] {
        guard text.contains("@") else { return [] }
        let source = text as NSString
        return mentionPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap {
            let digits = $0.range(at: 1)
            guard digits.location != NSNotFound else { return nil }
            return ($0.range, source.substring(with: digits))
        }
    }

    func resolvingMentions(in text: String) -> String {
        mentionText(text).text
    }

    func mentionText(_ text: String) -> (text: String, mentions: [WhatsAppMention]) {
        let matches = Self.mentions(in: text)
        guard !matches.isEmpty else { return (text, []) }
        let result = NSMutableString(string: text)
        var mentions = [WhatsAppMention]()
        var offset = 0
        for (range, digits) in matches {
            let lid = digits + "@lid"
            let phone = digits + "@s.whatsapp.net"
            let candidates = [lid, phone].filter {
                let id = key($0)
                return canonical[$0] != nil || linkedJID == id || names[id] != nil || profiles[id] != nil || senderNames[id] != nil
            }
            let verified = Set(candidates.map(key))
            guard verified.count == 1, let id = verified.first else { continue }
            let label = id == linkedJID ? "You" : person(id, suggested: "")
            let replacement = "@" + label
            let start = range.location + offset
            let length = replacement.utf16.count
            result.replaceCharacters(in: NSRange(location: start, length: range.length), with: replacement)
            mentions.append(WhatsAppMention(range: NSRange(location: start, length: length), jid: id, name: label))
            offset += length - range.length
        }
        return (result as String, mentions)
    }

    public func isOutgoing(chat: String, sender: String, reported: Bool) -> Bool {
        guard chat.hasSuffix("@g.us"),
              sender.hasSuffix("@lid") || sender.hasSuffix("@s.whatsapp.net") else { return reported }
        guard let linkedJID else { return false }
        return key(sender) == key(linkedJID)
    }

    public static func userIdentity(_ jid: String) -> String {
        guard let colon = jid.firstIndex(of: ":"), let at = jid.lastIndex(of: "@"), colon < at,
              jid.hasSuffix("@s.whatsapp.net") || jid.hasSuffix("@lid") else { return jid }
        let device = jid[jid.index(after: colon)..<at]
        guard !device.isEmpty, device.allSatisfy(\.isNumber) else { return jid }
        return String(jid[..<colon]) + jid[at...]
    }

    public func portraitIdentities(for jid: String) -> [String] {
        let primary = key(jid)
        if let alias = portraitAliases[primary] { return [primary, alias] }
        return [primary]
    }

    public func key(_ jid: String) -> String {
        let user = Self.userIdentity(jid)
        return canonical[user] ?? user
    }

    static func human(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              !["lid", "g.us", "s.whatsapp.net", "c.us"].contains(value.components(separatedBy: "@").last ?? ""),
              value.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || $0.properties.isEmojiPresentation }) else { return nil }
        return value
    }

    public func title(_ chat: WhatsAppChat) -> String {
        if chat.kind == "group" { return groups[chat.jid] ?? Self.human(chat.name) ?? "Unnamed group" }
        return person(chat.jid, suggested: chat.name)
    }

    public func person(_ jid: String, suggested: String) -> String {
        let id = key(jid)
        if let name = names[id] ?? profiles[id]?.text ?? Self.human(suggested) ?? senderNames[id] { return name }
        let address = id.components(separatedBy: "@")
        if address.count == 2, address[1] == "s.whatsapp.net", address[0].allSatisfy(\.isNumber) {
            return "+" + address[0]
        }
        return "Unknown contact"
    }

    public func relayDirectory() -> (names: [String: String], groups: [String: String], aliases: [String: String]) {
        var resolvedNames: [String: String] = [:]
        let allIDs = Set(names.keys).union(profiles.keys).union(senderNames.keys)
        for rawID in allIDs {
            let id = key(rawID)
            if let display = names[id] ?? profiles[id]?.text ?? senderNames[id] {
                resolvedNames[id] = display
            }
        }
        return (resolvedNames, groups, canonical)
    }

    public mutating func applyRelayDirectory(owner: String, names incomingNames: [String: String],
                                             groups incomingGroups: [String: String],
                                             aliases incomingAliases: [String: String]) {
        linkedJID = owner.isEmpty ? nil : Self.userIdentity(owner)
        canonical.removeAll(keepingCapacity: true)
        portraitAliases.removeAll(keepingCapacity: true)
        for (lid, jid) in incomingAliases {
            canonical[lid] = jid
            portraitAliases[jid] = lid
        }
        self.names = incomingNames
        self.groups = incomingGroups
    }
}
#endif
