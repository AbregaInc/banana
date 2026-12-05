#if !BANANA_PUBLIC
import Foundation

struct MailDirectories: Sendable {

    let root: URL

    var intent: URL { root.appendingPathComponent("Intent", isDirectory: true) }
    var intentAttachments: URL { intent.appendingPathComponent("Attachments", isDirectory: true) }
    var cache: URL { root.appendingPathComponent("Cache", isDirectory: true) }
    var attachments: URL { cache.appendingPathComponent("Attachments.noindex", isDirectory: true) }
    var remote: URL { cache.appendingPathComponent("Remote.noindex", isDirectory: true) }

    var intentDatabase: URL { intent.appendingPathComponent("intent.sqlite") }
    var indexDatabase: URL { cache.appendingPathComponent("index.sqlite") }
    var searchDatabase: URL { cache.appendingPathComponent("search.sqlite") }
    var blobsDatabase: URL { cache.appendingPathComponent("blobs.sqlite") }
    var firstPage: URL { Self.firstPage(under: root) }

    static func indexDatabase(under root: URL) -> URL {
        root.appendingPathComponent("Cache", isDirectory: true).appendingPathComponent("index.sqlite")
    }

    static func firstPage(under root: URL) -> URL {
        root.appendingPathComponent("Cache", isDirectory: true).appendingPathComponent("first-page.json")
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
