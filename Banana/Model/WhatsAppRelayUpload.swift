import Foundation

struct MessagingRelayAttachment: Codable, Equatable, Sendable {
    var uploadID: String
    var filename: String
    var bytes: Int
}

struct MessagingRelayUploadChunk: Codable, Equatable, Sendable {
    static let operation = "whatsapp.hub.upload.v1"
    static let largestChunk = 1 << 20

    var ownerJID: String
    var uploadID: String
    var filename: String
    var total: Int
    var offset: Int
    var dataBase64: String
}

struct MessagingRelayUploadReceipt: Codable, Equatable, Sendable {
    var uploadID: String
    var received: Int
}

enum WhatsAppRelayUploadFailure: LocalizedError, Equatable {
    case invalid
    case tooLarge
    case stalled

    var errorDescription: String? {
        switch self {
        case .invalid: "The photo or video could not be read."
        case .tooLarge: "This file is too large to send on WhatsApp."
        case .stalled: "The photo or video did not reach your Mac."
        }
    }
}

struct WhatsAppRelayUploads: Sendable {
    static let largest = 100 * 1024 * 1024
    static let retained: TimeInterval = 24 * 60 * 60

    let directory: URL

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id != "." && id != ".."
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ":-_.".unicodeScalars.contains($0) }
            && id.unicodeScalars.allSatisfy(\.isASCII)
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 200 && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":")
    }

    func receive(_ chunk: MessagingRelayUploadChunk) throws -> MessagingRelayUploadReceipt {
        guard Self.validID(chunk.uploadID), Self.validName(chunk.filename), chunk.total > 0, chunk.offset >= 0,
              let data = Data(base64Encoded: chunk.dataBase64), data.count <= MessagingRelayUploadChunk.largestChunk else {
            throw WhatsAppRelayUploadFailure.invalid
        }
        guard chunk.total <= Self.largest, chunk.offset + data.count <= chunk.total else { throw WhatsAppRelayUploadFailure.tooLarge }
        let manager = FileManager.default
        let folder = directory.appending(path: chunk.uploadID, directoryHint: .isDirectory)
        let file = folder.appending(path: chunk.filename)
        if let present = try? manager.contentsOfDirectory(atPath: folder.path), present != [chunk.filename] {
            try? manager.removeItem(at: folder)
        }
        var received = size(of: file)
        if received > chunk.total {
            try? manager.removeItem(at: file)
            received = 0
        }
        guard chunk.offset == received, !data.isEmpty else {
            return MessagingRelayUploadReceipt(uploadID: chunk.uploadID, received: received)
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if received == 0 {
            try data.write(to: file)
        } else {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
        return MessagingRelayUploadReceipt(uploadID: chunk.uploadID, received: received + data.count)
    }

    func file(for attachment: MessagingRelayAttachment) -> URL? {
        guard Self.validID(attachment.uploadID), Self.validName(attachment.filename) else { return nil }
        let file = directory.appending(path: attachment.uploadID, directoryHint: .isDirectory).appending(path: attachment.filename)
        return size(of: file) == attachment.bytes && attachment.bytes > 0 ? file : nil
    }

    func remove(_ uploadID: String) {
        guard Self.validID(uploadID) else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: uploadID, directoryHint: .isDirectory))
    }

    func sweep(now: Date = Date()) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for folder in folders {
            let touched = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(touched) > Self.retained { try? manager.removeItem(at: folder) }
        }
    }

    private func size(of file: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
    }

    static func send(
        file: URL,
        attachment: MessagingRelayAttachment,
        owner: String,
        deliver: (MessagingRelayUploadChunk) async throws -> MessagingRelayUploadReceipt
    ) async throws {
        guard attachment.bytes > 0 else { throw WhatsAppRelayUploadFailure.invalid }
        guard attachment.bytes <= largest else { throw WhatsAppRelayUploadFailure.tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = 0
        var stalls = 0
        while offset < attachment.bytes {
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: min(MessagingRelayUploadChunk.largestChunk, attachment.bytes - offset)) ?? Data()
            guard !data.isEmpty else { throw WhatsAppRelayUploadFailure.invalid }
            let receipt = try await deliver(MessagingRelayUploadChunk(
                ownerJID: owner, uploadID: attachment.uploadID, filename: attachment.filename,
                total: attachment.bytes, offset: offset, dataBase64: data.base64EncodedString()
            ))
            guard receipt.uploadID == attachment.uploadID, (0...attachment.bytes).contains(receipt.received) else {
                throw WhatsAppRelayUploadFailure.stalled
            }
            stalls = receipt.received > offset ? 0 : stalls + 1
            guard stalls < 2 else { throw WhatsAppRelayUploadFailure.stalled }
            offset = receipt.received
        }
    }
}

struct WhatsAppStagedMedia: Sendable {
    static let largest = WhatsAppRelayUploads.largest

    let root: URL

    func stage(_ data: Data, named name: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try data.write(to: file)
        return file
    }

    func adopt(_ source: URL, named name: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try FileManager.default.moveItem(at: source, to: file)
        return file
    }

    func current(_ path: String) -> URL? {
        let stored = URL(fileURLWithPath: path)
        let folder = stored.deletingLastPathComponent().lastPathComponent
        guard WhatsAppRelayUploads.validID(folder), WhatsAppRelayUploads.validName(stored.lastPathComponent) else { return nil }
        let file = root.appending(path: folder, directoryHint: .isDirectory).appending(path: stored.lastPathComponent)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func remove(_ path: String) {
        guard let file = current(path) else { return }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func release(before: [String?], after: [String?]) {
        let kept = Set(after.compactMap { $0 })
        for path in Set(before.compactMap { $0 }) where !kept.contains(path) { remove(path) }
    }

    func sweep(keeping paths: [String?], stagedBefore cutoff: Date) {
        let kept = Set(paths.compactMap { $0.flatMap(current)?.deletingLastPathComponent().lastPathComponent })
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for folder in folders where !kept.contains(folder.lastPathComponent) {
            let staged = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if staged < cutoff { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
