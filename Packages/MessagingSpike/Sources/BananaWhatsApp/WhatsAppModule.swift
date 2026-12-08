#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation

public enum WhatsAppAction {
    case pair
    case pairInApp
    case sync
    case conversations
    case inboxChats(Int)
    case recentTexts(Int)
    case earlier(String, String)
    case changes(checkpoint: String?)
    case history(String)
    case contacts, groups, linkedAccount
    case vote(chat: String, poll: String, options: [String])
    case profilePreview(String)
    case identities([String])
    case react(chat: String, message: String, sender: String, emoji: String)
    case downloadMedia(chat: String, message: String, recover: Bool)
    case send(String, String)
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
        if directory.appending(path: ".send.sock").path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) {
            return directory
        }
        var info = stat()
        guard stat(directory.path, &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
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
        var arguments = ["--store", store.path]
        switch action {
        case .pair: arguments += ["auth"]
        case .pairInApp: arguments += ["--events", "auth", "--qr-format", "text", "--idle-exit", "3s"]
        case .sync: arguments += ["--events", "sync", "--follow", "--presence-mode", "quiet"]
        case .conversations: arguments += ["--read-only", "--json", "chats", "list"]
        case let .inboxChats(limit):
            arguments += ["--read-only", "--json", "chats", "list", "--no-archived", "--limit", String(limit)]
        case let .recentTexts(limit):
            arguments += ["--read-only", "--json", "messages", "list", "--limit", String(limit)]
        case let .earlier(jid, cursor):
            try validate(jid)
            arguments += ["--read-only", "--json", "messages", "list", "--chat", jid, "--cursor", cursor]
        case let .changes(checkpoint):
            arguments += ["--read-only", "--json", "messages", "changes"]
            arguments += checkpoint.map { ["--since", $0] } ?? ["--checkpoint"]
        case let .history(jid):
            try validate(jid)
            arguments += ["--read-only", "--json", "messages", "list", "--chat", jid]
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
        case let .profilePreview(jid):
            try validate(jid)
            guard !jid.hasSuffix("@g.us") else { throw WhatsAppFailure.invalidConversation }
            arguments += ["--timeout", "6s", "--json", "profile", "picture-info", "--sync-owner-preview", "--jid", jid]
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
        case let .send(jid, text):
            try validate(jid)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WhatsAppFailure.emptyReply }
            arguments += ["--json", "send", "text", "--to", jid, "--message", text, "--no-preview"]
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        return process
    }
}
#endif
