#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation
import SystemConfiguration

public enum WhatsAppAction {
    case pair
    case pairInApp
    case sync
    case conversations
    case archivedChats(String, limit: Int)
    case inboxChats(Int, unreadOnly: Bool = false)
    case recentTexts(Int)
    case earlier(String, String)
    case changes(checkpoint: String?)
    case context(chat: String, message: String, before: Int = 0, after: Int = 0)
    case search(String, limit: Int, cursor: String?)
    public enum ChatChange: String { case archive, unarchive, read = "mark-read", unread = "mark-unread" }
    case changeChat(String, ChatChange)
    case markRead(chat: String, through: String)
    case readReceipts(chat: String, through: String?)
    case history(String, limit: Int? = nil)
    case contacts, groups, linkedAccount
    case vote(chat: String, poll: String, options: [String])
    case createPoll(chat: String, question: String, options: [String], multiple: Bool)
    case attach(chat: String, file: URL, caption: String, quote: String = "", sender: String = "", mentions: [String] = [])
    case voice(chat: String, file: URL)
    case reply(chat: String, message: String, sender: String, text: String, mentions: [String] = [])
    case forward(chat: String, message: String, to: String)
    case revoke(chat: String, message: String)
    case edit(chat: String, message: String, text: String)
    public enum CardAction: String { case addOption = "add_option", eventResponse = "event_response", joinInvite = "join_invite" }
    case respond(chat: String, message: String, action: CardAction, value: String)
    case select(chat: String, message: String, type: String, option: String)
    case timer(chat: String, seconds: Int)
    case profilePreview(String, full: Bool = false)
    case identities([String])
    case react(chat: String, message: String, sender: String, emoji: String)
    case downloadMedia(chat: String, message: String, recover: Bool)
    case send(String, String, mentions: [String] = [])
}

extension WhatsAppAction {
    public static func message(_ chat: String, text: String, mentions: [WhatsAppMention]) -> Self {
        let (wire, jids) = WhatsAppMention.outgoing(text, mentions: mentions)
        return .send(chat, wire, mentions: jids)
    }

    public static func attachment(_ chat: String, file: URL, caption: String, quote: String = "", sender: String = "", mentions: [WhatsAppMention]) -> Self {
        let (wire, jids) = WhatsAppMention.outgoing(caption, mentions: mentions)
        return .attach(chat: chat, file: file, caption: wire, quote: quote, sender: sender, mentions: jids)
    }

    public func acknowledged(_ data: Data, in chat: String, names: WhatsAppNames) -> Bool {
        guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              envelope["success"] as? Bool == true, let receipt = envelope["data"] as? [String: Any],
              let to = receipt["to"] as? String, names.key(to) == names.key(chat) else { return false }
        if case let .timer(requested, seconds) = self {
            return names.key(requested) == names.key(chat) && receipt["action"] as? String == "timer" && receipt["seconds"] as? Int == seconds
        }
        guard let id = receipt["id"] as? String, !id.isEmpty else { return false }
        switch self {
        case let .createPoll(_,question,options,_):
            return receipt["sent"] as? Bool == true && receipt["question"] as? String == question && receipt["options"] as? [String] == options
        case let .forward(_, target, destination):
            return names.key(destination) == names.key(chat) && receipt["forwarded"] as? Bool == true && receipt["source"] as? String == target
        case let .revoke(_, target):
            return receipt["revoked"] as? Bool == true && receipt["target"] as? String == target
        case let .edit(_,target,text):
            return receipt["edited"] as? Bool == true && receipt["target"] as? String == target && receipt["message"] as? String == text
        case let .respond(_, target, action, value):
            return receipt["sent"] as? Bool == true && receipt["target"] as? String == target &&
                receipt["action"] as? String == action.rawValue && receipt["value"] as? [String] == [value]
        case let .select(_,target,type,option):
            let selected = receipt["selected"] as? [String: Any]
            return receipt["sent"] as? Bool == true && receipt["target"] as? String == target && selected?["id"] as? String == option && selected?["type"] as? String == type
        case .attach, .voice, .reply, .send: return receipt["sent"] as? Bool == true
        default: return false
        }
    }

    public func acknowledgedID(_ data: Data, in chat: String, names: WhatsAppNames) -> String? {
        guard acknowledged(data, in: chat, names: names),
              let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let receipt = envelope["data"] as? [String: Any],
              let id = receipt["id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    public var confirmationKind: WhatsAppReply.ActionKind {
        switch self {
        case .send, .attach, .voice, .reply:
            return .send
        case .edit:
            return .edit
        case .forward:
            return .forward
        case .timer:
            return .timer
        case .createPoll:
            return .poll
        case .revoke:
            return .delete
        case let .respond(_, _, action, _):
            return action == .addOption ? .addOption : .cardAction
        case .select:
            return .cardAction
        default:
            return .cardAction
        }
    }
}

public enum WhatsAppFailure: Error {
    case invalidConversation
    case emptyReply
}

public struct WhatsAppModule {
    public let executable: URL
    public let store: URL

    public init(executable: URL, store: URL) {
        self.executable = executable
        self.store = store
    }

    public static func socketStore(_ directory: URL) throws -> URL {
        if directory.appending(path: ".send.sock").path(percentEncoded: false).utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) {
            return directory
        }
        var info = stat()
        guard stat(directory.path(percentEncoded: false), &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
        return URL(filePath: "/.vol/\(UInt32(bitPattern: info.st_dev))/\(info.st_ino)")
    }

    private func validate(_ jid: String) throws {
        let parts = jid.components(separatedBy: "@")
        guard parts.count == 2, ["s.whatsapp.net", "lid", "g.us"].contains(parts[1]),
              !parts[0].isEmpty, parts[0].first?.isNumber == true,
              parts[0].allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-") }) else {
            throw WhatsAppFailure.invalidConversation
        }
    }

    public static func profilePreviewURL(_ data: Data, for jid: String) -> URL? {
        struct Preview: Decodable { let jid: String; let url: URL? }
        struct Response: Decodable { let success: Bool; let data: Preview? }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.success,
              response.data?.jid == jid, let url = response.data?.url, url.scheme == "https",
              let host = url.host?.lowercased(),
              ["whatsapp.net", "whatsapp.com", "fbcdn.net"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return nil }
        return url
    }

    public func process(for action: WhatsAppAction) throws -> Process {
        var arguments = ["--store", store.path(percentEncoded: false)]
        switch action {
        case .pair: arguments += ["auth"]
        case .pairInApp: arguments += ["--events", "auth", "--qr-format", "text", "--idle-exit", "3s"]
        case .sync: arguments += ["--events", "sync", "--follow", "--presence-mode", "quiet"]
        case .conversations: arguments += ["--read-only", "--json", "chats", "list"]
        case let .archivedChats(query, limit):
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (1...100).contains(limit) else {
                throw WhatsAppFailure.invalidConversation
            }
            arguments += ["--read-only", "--json", "chats", "list", "--archived", "--query", query, "--limit", String(limit)]
        case let .inboxChats(limit, unreadOnly):
            arguments += ["--read-only", "--json", "chats", "list", "--no-archived", "--limit", String(limit)]
            if unreadOnly { arguments.append("--unread") }
        case let .recentTexts(limit):
            arguments += ["--read-only", "--json", "messages", "list", "--limit", String(limit)]
        case let .earlier(jid, cursor):
            try validate(jid)
            arguments += ["--read-only", "--json", "messages", "list", "--chat", jid, "--cursor", cursor]
        case let .changes(checkpoint):
            arguments += ["--read-only", "--json", "messages", "changes"]
            arguments += checkpoint.map { ["--since", $0] } ?? ["--checkpoint"]
        case let .context(chat, message, before, after):
            try validate(chat)
            guard !message.isEmpty, before >= 0, after >= 0 else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--read-only", "--json", "messages", "context", "--chat", chat, "--id", message, "--before", String(before), "--after", String(after)]
        case let .search(query, limit, cursor):
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (1...100).contains(limit) else {
                throw WhatsAppFailure.invalidConversation
            }
            arguments += ["--read-only", "--json", "messages", "search", "--limit", String(limit)]
            if let cursor { arguments += ["--cursor", cursor] }
            arguments += ["--", query]
        case let .changeChat(chat, change):
            try validate(chat)
            arguments += ["--json", "chats", change.rawValue, "--chat", chat]
        case let .markRead(chat, message):
            try validate(chat)
            guard !message.isEmpty, message == message.trimmingCharacters(in: .whitespacesAndNewlines) else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json", "chats", "mark-read", "--chat", chat, "--through-message-id", message]
        case let .readReceipts(chat, through):
            try validate(chat)
            arguments += ["--json", "chats", "mark-read", "--chat", chat]
            if let through {
                guard !through.isEmpty, through == through.trimmingCharacters(in: .whitespacesAndNewlines) else { throw WhatsAppFailure.invalidConversation }
                arguments += ["--through-message-id", through]
            }
            arguments.append("--receipts")
        case let .history(jid, limit):
            try validate(jid)
            arguments += ["--read-only", "--json", "messages", "list", "--chat", jid]
            if let limit {
                guard (1...WhatsAppInbox.UnreadDivider.longestPage).contains(limit) else { throw WhatsAppFailure.invalidConversation }
                arguments += ["--limit", String(limit)]
            }
        case .groups: arguments += ["--read-only", "--json", "groups", "list", "--limit", "100000"]
        case .linkedAccount: arguments += ["--read-only", "--json", "auth", "status"]
        case .contacts:
            arguments += ["--read-only", "--json", "contacts", "search", "@", "--limit", "100000"]
        case let .vote(chat, poll, options):
            try validate(chat)
            guard !poll.isEmpty, options.allSatisfy({ !$0.isEmpty }), Set(options).count == options.count else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json", "poll", "vote", "--to", chat, "--id", poll]
            if options.isEmpty { arguments.append("--retract") }
            else { arguments += options.flatMap { ["--option", $0] } }
        case let .createPoll(chat, question, options, multiple):
            try validate(chat)
            guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (2...12).contains(options.count), options.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  Set(options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }).count == options.count else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","send","poll","--to",chat,"--question",question,"--multi",String(multiple ? options.count : 1)]
            arguments += options.flatMap { ["--option",$0] }
        case let .attach(chat, file, caption, quote, sender, mentions):
            try validate(chat)
            guard file.isFileURL else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","send","file","--to",chat,"--file",file.path(percentEncoded: false)]
            if !caption.isEmpty { arguments += ["--caption",caption] }
            if !quote.isEmpty {
                arguments += ["--reply-to", quote]
                if !sender.isEmpty { try validate(sender); arguments += ["--reply-to-sender", sender] }
            }
            for jid in mentions { try validate(jid); guard !jid.hasSuffix("@g.us") else { throw WhatsAppFailure.invalidConversation }; arguments += ["--mention", jid] }
        case let .voice(chat,file):
            try validate(chat)
            guard file.isFileURL else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","send","voice","--to",chat,"--file",file.path(percentEncoded: false)]
        case let .reply(chat, message, sender, text, mentions):
            try validate(chat)
            guard !message.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WhatsAppFailure.emptyReply }
            arguments += ["--json","send","text","--to",chat,"--message",text,"--reply-to",message,"--no-preview"]
            if !sender.isEmpty { try validate(sender); arguments += ["--reply-to-sender",sender] }
            for jid in mentions { try validate(jid); guard !jid.hasSuffix("@g.us") else { throw WhatsAppFailure.invalidConversation }; arguments += ["--mention",jid] }
        case let .forward(chat, message, destination):
            try validate(chat)
            try validate(destination)
            guard !message.isEmpty else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","messages","forward","--chat",chat,"--id",message,"--to",destination]
        case let .revoke(chat, message):
            try validate(chat)
            guard !message.isEmpty else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","messages","delete","--chat",chat,"--id",message]
        case let .edit(chat, message, text):
            try validate(chat)
            guard !message.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WhatsAppFailure.emptyReply }
            arguments += ["--json","messages","edit","--chat",chat,"--id",message,"--message",text]
        case let .respond(chat, message, action, value):
            try validate(chat)
            guard !message.isEmpty else { throw WhatsAppFailure.invalidConversation }
            switch action {
            case .addOption: guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 100 else { throw WhatsAppFailure.invalidConversation }
            case .eventResponse: guard ["GOING","NOT_GOING","MAYBE"].contains(value) else { throw WhatsAppFailure.invalidConversation }
            case .joinInvite: guard value.isEmpty else { throw WhatsAppFailure.invalidConversation }
            }
            arguments += ["--json","messages","respond","--chat",chat,"--id",message,"--action",action.rawValue,"--value",value]
        case let .select(chat, message, type, option):
            try validate(chat)
            guard !message.isEmpty, !option.isEmpty, ["quick_reply","list_row"].contains(type) else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","send","select","--to",chat,"--id",message,"--type",type,"--button-id",option]
        case let .timer(chat, seconds):
            try validate(chat)
            guard [0,86400,604800,7776000].contains(seconds) else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json","messages","timer","--chat",chat,"--seconds",String(seconds)]
        case let .profilePreview(jid, full):
            try validate(jid)
            arguments += ["--timeout", "6s", "--json", "profile", "picture-info", "--sync-owner-preview", "--jid", jid]
            if full { arguments.append("--preview=false") }
        case let .identities(ids):
            for id in ids { try validate(id) }
            arguments += ["--read-only", "--json", "contacts", "resolve"] + ids
        case let .react(chat, message, sender, emoji):
            try validate(chat)
            guard !message.isEmpty, !chat.hasSuffix("@g.us") || !sender.isEmpty else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json", "send", "react", "--to", chat, "--id", message, "--reaction", emoji]
            if !sender.isEmpty { arguments += ["--sender", sender] }
        case let .downloadMedia(chat, message, recover):
            try validate(chat)
            guard !message.isEmpty else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--json", "media", "download", "--chat", chat, "--id", message]
            if recover { arguments.append("--retry-on-phone") }
        case let .send(jid, text, mentions):
            try validate(jid)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WhatsAppFailure.emptyReply }
            arguments += ["--json", "send", "text", "--to", jid, "--message", text, "--no-preview"]
            for participant in mentions { try validate(participant); guard !participant.hasSuffix("@g.us") else { throw WhatsAppFailure.invalidConversation }; arguments += ["--mention",participant] }
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        switch action {
        case .pair, .pairInApp, .sync:
            var environment = ProcessInfo.processInfo.environment
            let name = SCDynamicStoreCopyComputerName(nil, nil) as String?
            environment["WACLI_DEVICE_LABEL"] = WhatsAppDeviceLabel.make(name)
            process.environment = environment
        default:
            break
        }
        return process
    }
}
#endif
