#if !BANANA_PUBLIC
import Foundation

struct MailDirectories: Sendable {

    let root: URL

    var intent: URL { root.appending(path: "Intent", directoryHint: .isDirectory) }
    var intentAttachments: URL { intent.appending(path: "Attachments", directoryHint: .isDirectory) }
    var cache: URL { root.appending(path: "Cache", directoryHint: .isDirectory) }
    var attachments: URL { cache.appending(path: "Attachments.noindex", directoryHint: .isDirectory) }
    var remote: URL { cache.appending(path: "Remote.noindex", directoryHint: .isDirectory) }

    var intentDatabase: URL { intent.appending(path: "intent.sqlite") }
    var indexDatabase: URL { cache.appending(path: "index.sqlite") }
    var searchDatabase: URL { cache.appending(path: "search.sqlite") }
    var blobsDatabase: URL { cache.appending(path: "blobs.sqlite") }
    var firstPage: URL { Self.firstPage(under: root) }

    static func indexDatabase(under root: URL) -> URL {
        root.appending(path: "Cache", directoryHint: .isDirectory).appending(path: "index.sqlite")
    }

    static func firstPage(under root: URL) -> URL {
        root.appending(path: "Cache", directoryHint: .isDirectory).appending(path: "first-page.json")
    }

    init(root: URL, attributes: MailFileAttributes = .live) throws {
        attributes.requireOffMain()
        self.root = root

        let untilFirstUnlock = FileProtectionType.completeUntilFirstUserAuthentication
        let whenUnlocked = FileProtectionType.complete
        let plan: [(url: URL, protection: FileProtectionType, excludeFromBackup: Bool)] = [
            (root, untilFirstUnlock, false),
            (intent, untilFirstUnlock, true),
            (intentAttachments, untilFirstUnlock, false),
            (cache, untilFirstUnlock, true),
            (attachments, whenUnlocked, false),
            (remote, whenUnlocked, false),
        ]
        for step in plan {
            do {
                try FileManager.default.createDirectory(at: step.url, withIntermediateDirectories: true)
            } catch {
                throw MailFileError.failed(.directory, code: (error as NSError).code)
            }
            try attributes.protect(step.url, step.protection)
            if step.excludeFromBackup { try attributes.excludeFromBackup(step.url) }
        }
    }
}

#endif
