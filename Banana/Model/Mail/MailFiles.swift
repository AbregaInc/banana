#if !BANANA_PUBLIC
import Foundation

struct MailQuarantine: Equatable, Sendable {
    var origin: URL?
    init(origin: URL? = nil) { self.origin = origin }
}

enum MailFileError: Error, Equatable, Sendable, CustomStringConvertible {
    enum Step: String, Sendable { case create, move, protect, quarantine, backupExclusion, directory, sync }
    case failed(Step, code: Int)

    var description: String {
        switch self {
        case .failed(let step, let code): return "MailFileError.\(step.rawValue)(\(code))"
        }
    }
}

struct MailFileAttributes: Sendable {
    var protect: @Sendable (_ url: URL, _ type: FileProtectionType) throws -> Void
    var excludeFromBackup: @Sendable (_ url: URL) throws -> Void
    var quarantine: @Sendable (_ url: URL, _ quarantine: MailQuarantine) throws -> Void
    var synchronize: @Sendable (_ url: URL) throws -> Void
    var requireOffMain: @Sendable () -> Void

    static let live = MailFileAttributes(
        protect: { url, type in
            #if os(macOS)
            _ = (url, type)
            #else
            do {
                try FileManager.default.setAttributes([.protectionKey: type], ofItemAtPath: url.path(percentEncoded: false))
            } catch {
                throw MailFileError.failed(.protect, code: (error as NSError).code)
            }
            #endif
        },
        excludeFromBackup: { url in
            do {
                var url = url
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            } catch {
                throw MailFileError.failed(.backupExclusion, code: (error as NSError).code)
            }
        },
        quarantine: { url, quarantine in
            #if os(macOS)
            do {
                var url = url
                var values = URLResourceValues()
                var properties: [String: Any] = [
                    "LSQuarantineType": "LSQuarantineTypeEmailAttachment",
                ]
                if let bundle = Bundle.main.bundleIdentifier {
                    properties["LSQuarantineAgentBundleIdentifier"] = bundle
                }
                if let origin = quarantine.origin {
                    properties["LSQuarantineOriginURL"] = origin
                }
                values.quarantineProperties = properties
                try url.setResourceValues(values)
            } catch {
                throw MailFileError.failed(.quarantine, code: (error as NSError).code)
            }
            #else
            _ = (url, quarantine)
            #endif
        },
        synchronize: { url in
            let descriptor = open(url.path(percentEncoded: false), O_RDONLY)
            guard descriptor >= 0 else { throw MailFileError.failed(.sync, code: Int(errno)) }
            defer { close(descriptor) }
            if fcntl(descriptor, F_FULLFSYNC) == -1 && fsync(descriptor) == -1 {
                throw MailFileError.failed(.sync, code: Int(errno))
            }
        },
        requireOffMain: {
            guard pthread_main_np() != 0 else { return }
            #if DEBUG
            dispatchPrecondition(condition: .notOnQueue(.main))
            preconditionFailure("mail's file work is not for the main thread (invariant 10)")
            #endif
        })
}

enum MailFileDurability: Sendable {
    case atomic
    case synced
}

enum MailFiles {

    static let temporaryPrefix = ".mail-"
    static let temporarySuffix = ".partial"

    static func isTemporaryName(_ name: String) -> Bool {
        name.hasPrefix(temporaryPrefix) && name.hasSuffix(temporarySuffix)
    }

    static func temporaryURL(beside destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appending(path: "\(temporaryPrefix)\(UUID().uuidString)\(temporarySuffix)", directoryHint: .notDirectory)
    }

    static func createTemporary(beside destination: URL,
                                attributes: MailFileAttributes = .live) throws -> URL {
        attributes.requireOffMain()
        let url = temporaryURL(beside: destination)
        let descriptor = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else { throw MailFileError.failed(.create, code: Int(errno)) }
        close(descriptor)
        return url
    }

    static func install(temporary: URL,
                        at destination: URL,
                        protection: FileProtectionType,
                        quarantine: MailQuarantine?,
                        durability: MailFileDurability,
                        attributes: MailFileAttributes = .live) throws {
        attributes.requireOffMain()

        do {
            if let quarantine { try attributes.quarantine(temporary, quarantine) }
            if durability == .synced { try attributes.synchronize(temporary) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }

        if rename(temporary.path(percentEncoded: false), destination.path(percentEncoded: false)) != 0 {
            let code = Int(errno)
            try? FileManager.default.removeItem(at: temporary)
            throw MailFileError.failed(.move, code: code)
        }

        do {
            if durability == .synced { try attributes.synchronize(destination.deletingLastPathComponent()) }
            try attributes.protect(destination, protection)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    static func install(_ data: Data,
                        at destination: URL,
                        protection: FileProtectionType,
                        quarantine: MailQuarantine?,
                        durability: MailFileDurability,
                        attributes: MailFileAttributes = .live) throws {
        attributes.requireOffMain()
        let temporary = temporaryURL(beside: destination)
        do {
            try data.write(to: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw MailFileError.failed(.create, code: (error as NSError).code)
        }
        try install(temporary: temporary, at: destination, protection: protection,
                    quarantine: quarantine, durability: durability, attributes: attributes)
    }
}

#endif
