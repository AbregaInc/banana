#if !BANANA_PUBLIC
import Foundation

enum MailIntake {

    nonisolated static var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "BananaMailIntake", directoryHint: .isDirectory)
    }

    nonisolated static func copy(_ source: URL, into directory: URL, named: String? = nil,
                                 quarantine: MailQuarantine? = nil) throws -> (url: URL, name: String, bytes: Int) {
        let name = MailFileName.safe(named ?? source.lastPathComponent)
        let own = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let destination = own.appending(path: name)
        let temporary = try MailFiles.createTemporary(beside: destination)
        do {
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }
            let writer = try FileHandle(forWritingTo: temporary)
            defer { try? writer.close() }
            var total = 0
            while true {
                let chunk = try autoreleasepool { try reader.read(upToCount: 1 << 20) } ?? Data()
                if chunk.isEmpty { break }
                try writer.write(contentsOf: chunk)
                total += chunk.count
            }
            try writer.close()
            try MailFiles.install(temporary: temporary, at: destination,
                                  protection: .completeUntilFirstUserAuthentication,
                                  quarantine: quarantine, durability: .atomic)
            return (destination, name, total)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    nonisolated static func keep(_ offered: URL) async -> URL? {
        await Task.detached { try? copy(offered, into: folder).url }.value
    }

    nonisolated static func keep(_ data: Data, named name: String) async -> URL? {
        await Task.detached { () -> URL? in
            let directory = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            let destination = directory.appending(path: MailFileName.safe(name))
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try MailFiles.install(data, at: destination, protection: .completeUntilFirstUserAuthentication,
                                      quarantine: nil, durability: .atomic)
                return destination
            } catch {
                return nil
            }
        }.value
    }

    nonisolated static func isKept(_ url: URL) -> Bool {
        url.standardizedFileURL.decodedPathWithoutTrailingSlashes.hasPrefix(folder.standardizedFileURL.decodedPathWithoutTrailingSlashes + "/")
    }

    nonisolated static func discard(_ kept: URL) async {
        guard isKept(kept) else { return }
        await Task.detached { try? FileManager.default.removeItem(at: kept.deletingLastPathComponent()) }.value
    }
}

#endif
