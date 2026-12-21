import CryptoKit
import Foundation

struct AssistantHistoryFiles {
    let root: URL
    let defaults: UserDefaults
    private let legacyOwner: String?

    init(root: URL, defaults: UserDefaults, previouslyBound: String?) {
        self.root = root
        self.defaults = defaults
        if defaults.object(forKey: "assistant.historyNamespaced") == nil {
            if let previouslyBound { defaults.set(previouslyBound, forKey: "assistant.legacyOwner") }
            defaults.set(true, forKey: "assistant.historyNamespaced")
        }
        legacyOwner = defaults.string(forKey: "assistant.legacyOwner")
    }

    var lastOwner: String? { defaults.string(forKey: "assistant.historyOwner") ?? legacyOwner }

    private func namespace(_ owner: String?) -> String? {
        guard let owner, owner != legacyOwner else { return nil }
        return SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func directory(for owner: String?) -> URL {
        guard let name = namespace(owner) else { return root.appending(path: "PiAssistant", directoryHint: .isDirectory) }
        return root.appending(path: "PiAccounts").appending(path: name, directoryHint: .isDirectory)
    }

    func key(_ key: String, for owner: String?) -> String {
        namespace(owner).map { key + "." + $0 } ?? key
    }

    func bind(_ owner: String) { defaults.set(owner, forKey: "assistant.historyOwner") }

    private static func draftPrefix(_ root: String) -> String { root + ".conversation." }

    static func draftKey(_ root: String, conversation: String) -> String {
        draftPrefix(root) + conversation
    }

    static func eraseDrafts(_ root: String, defaults: UserDefaults) {
        defaults.removeObject(forKey: root)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(draftPrefix(root)) {
            defaults.removeObject(forKey: key)
        }
    }

    func erase(_ owner: String?) throws {
        let url = directory(for: owner)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try FileManager.default.removeItem(at: url) }
        for setting in ["assistant.selection", "assistant.savedNotes"] {
            defaults.removeObject(forKey: key(setting, for: owner))
        }
        Self.eraseDrafts(key("assistant.draft", for: owner), defaults: defaults)
    }
}
