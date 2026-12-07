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
