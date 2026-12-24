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
        if let present = try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), present != [chunk.filename] {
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
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int) ?? 0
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
        let stored = URL(filePath: path)
        let folder = stored.deletingLastPathComponent().lastPathComponent
        guard WhatsAppRelayUploads.validID(folder), WhatsAppRelayUploads.validName(stored.lastPathComponent) else { return nil }
        let file = root.appending(path: folder, directoryHint: .isDirectory).appending(path: stored.lastPathComponent)
        return FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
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

enum WhatsAppRelayIssue: String, LocalizedError, CaseIterable, Sendable {
    case unavailable = "WhatsApp is unavailable on this Mac."
    case missing = "No WhatsApp account is set up on this Mac."
    case signedOut = "WhatsApp signed out on this Mac."
    case stopped = "WhatsApp sync stopped on this Mac."
    case starting = "WhatsApp is starting on this Mac."
    case busy = "This Mac is busy."
    case incompatible = "Update Banana on both devices."
    case failed = "Couldn’t sync WhatsApp with this Mac."

    var errorDescription: String? { rawValue }

    static func reported(_ reason: String?) -> Self? {
        guard let reason else { return nil }
        if reason == "WhatsApp is not linked on this Mac." { return .unavailable }
        return Self(rawValue: reason)
    }

    static func recovery(host: String?, paired: Bool, reachable: Bool, online: Bool, issue: Self?,
                         historyPaused: Bool = false) -> String? {
        let mac = host.flatMap { $0.isEmpty ? nil : $0 } ?? "your Mac"
        guard paired else { return "Choose a Mac in Desktop Link to sync WhatsApp." }
        switch issue {
        case .missing: return "Link WhatsApp in Banana Settings on \(mac)."
        case .signedOut: return "WhatsApp signed out. Reconnect in Banana Settings on \(mac)."
        case .stopped: return "WhatsApp sync stopped. Retry in Banana Settings on \(mac)."
        case .starting: return "WhatsApp is starting on \(mac)."
        case .unavailable: return "Check WhatsApp in Banana Settings on \(mac)."
        case .busy: return "\(mac) is busy. Try again shortly."
        case .incompatible: return "Update Banana here and on \(mac)."
        case .failed: return "Couldn’t sync WhatsApp with \(mac)."
        case nil:
            if !reachable { return "Can’t reach \(mac). Check that Banana is open." }
            if !online { return "WhatsApp is offline on \(mac)." }
            return historyPaused ? "Connected via \(mac). History sync is paused." : nil
        }
    }
}

struct WhatsAppHelperRecovery {
    private static let delays: [Duration] = [.zero, .seconds(15), .seconds(60)]
    private var attempts = 0
    private var account: String?
    private var retryAt: ContinuousClock.Instant?
    private var connectedAt: ContinuousClock.Instant?

    mutating func connected(at now: ContinuousClock.Instant = .now) {
        connectedAt = now
        retryAt = nil
    }

    mutating func stopped(account: String, pairing: Bool, replaced: Bool, at now: ContinuousClock.Instant = .now) {
        guard !pairing, !replaced else {
            self = Self()
            return
        }
        if self.account != account || connectedAt.map({ now - $0 >= .seconds(60) }) == true {
            attempts = 0
        }
        self.account = account
        connectedAt = nil
        retryAt = nil
        guard attempts < Self.delays.count else { return }
        retryAt = now + Self.delays[attempts]
        attempts += 1
    }

    func canRetry(account: String, revoked: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        guard !revoked, self.account == account, let retryAt else { return false }
        return now >= retryAt
    }
}

struct WhatsAppPublicationRegistry: Codable, Equatable {
    var stateIDs: Set<String> = []
    var threadIDs: Set<String> = []
    var actionIDs: Set<String> = []

    func matchesState(_ id: String, digest: String, cached: String?) -> Bool {
        stateIDs.contains(id) && digest == cached
    }

    func matchesThread(_ id: String, value: String, cached: String?) -> Bool {
        threadIDs.contains(id) && value == cached
    }

    var isEmpty: Bool {
        stateIDs.isEmpty && threadIDs.isEmpty && actionIDs.isEmpty
    }
}

enum WhatsAppCloudUpdate: Equatable, Sendable {
    case publish(String)
    case pause
    case remove

    static func plan(enabled: Bool, linkedAccount: String?, disconnecting: Bool = false) -> Self {
        guard enabled, !disconnecting else { return .remove }
        guard let linkedAccount, !linkedAccount.isEmpty else { return .pause }
        return .publish(linkedAccount)
    }
}

struct WhatsAppMobileComposerPolicy: Equatable, Sendable {
    let isUsingMacHub: Bool
    let isOnline: Bool
    let canSendNow: Bool
    let draft: String
    let hasAttachment: Bool
    let attachmentReady: Bool

    var requiresLiveMacForMedia: Bool {
        isUsingMacHub && !isOnline && hasAttachment
    }

    var canSend: Bool {
        guard canSendNow else { return false }
        if hasAttachment {
            return isOnline && !requiresLiveMacForMedia && attachmentReady
        }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var prompt: String {
        if isOnline { return "Message via WhatsApp" }
        if requiresLiveMacForMedia { return "Add a caption" }
        if canSendNow { return "Queue for Mac" }
        return isUsingMacHub ? "Mac offline" : "WhatsApp offline"
    }

    var statusNotice: String? {
        requiresLiveMacForMedia ? "Photos and videos need a live Mac connection" : nil
    }
}

struct WhatsAppMobileComposerErrors: Equatable, Sendable {
    var history: String?
    var composer: String?

    mutating func setHistory(_ message: String) {
        if history != message { history = message }
    }

    mutating func clearHistory() {
        if history != nil { history = nil }
    }

    mutating func setComposer(_ message: String) {
        composer = message
    }

    mutating func dismissComposer() {
        composer = nil
    }
}

struct WhatsAppComposerDraftMetadata: Codable, Equatable, Sendable {
    struct Attachment: Codable, Equatable, Sendable {
        let path: String
        let isVideo: Bool
    }

    var mentions: [MessagingRelayMention] = []
    var attachment: Attachment?
}

struct WhatsAppComposerDraftStore {
    struct RestoredAttachment: Equatable, Sendable {
        let file: URL
        let isVideo: Bool
    }

    struct Restored: Equatable, Sendable {
        let mentions: [MessagingRelayMention]
        let attachment: RestoredAttachment?
    }

    static let keyPrefix = "whatsappMobileComposer:"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(owner: String, chat: String) -> String {
        keyPrefix + MessagingSyncAdapter.threadRecordID(ownerJID: owner, chatJID: chat)
    }

    func load(owner: String, chat: String, staging: WhatsAppStagedMedia) -> Restored {
        let storageKey = Self.key(owner: owner, chat: chat)
        guard let data = defaults.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(WhatsAppComposerDraftMetadata.self, from: data) else {
            return Restored(mentions: [], attachment: nil)
        }
        var restoredAttachment: RestoredAttachment?
        if let saved = decoded.attachment {
            if let file = staging.current(saved.path) {
                restoredAttachment = RestoredAttachment(file: file, isVideo: saved.isVideo)
            } else {
                decoded.attachment = nil
                write(decoded, forKey: storageKey)
            }
        }
        return Restored(mentions: decoded.mentions, attachment: restoredAttachment)
    }

    func save(owner: String, chat: String, mentions: [MessagingRelayMention], attachment: RestoredAttachment?) {
        let metadata = WhatsAppComposerDraftMetadata(
            mentions: mentions,
            attachment: attachment.map { .init(path: $0.file.path(percentEncoded: false), isVideo: $0.isVideo) }
        )
        write(metadata, forKey: Self.key(owner: owner, chat: chat))
    }

    func clearOnSend(owner: String, chat: String) {
        defaults.removeObject(forKey: Self.key(owner: owner, chat: chat))
    }

    func discardAttachment(owner: String, chat: String, mentions: [MessagingRelayMention], staging: WhatsAppStagedMedia) {
        let storageKey = Self.key(owner: owner, chat: chat)
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(WhatsAppComposerDraftMetadata.self, from: data),
           let path = decoded.attachment?.path {
            staging.remove(path)
        }
        write(WhatsAppComposerDraftMetadata(mentions: mentions, attachment: nil), forKey: storageKey)
    }

    func clearAll(staging: WhatsAppStagedMedia) {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.keyPrefix) }
        for storageKey in keys {
            if let data = defaults.data(forKey: storageKey),
               let decoded = try? JSONDecoder().decode(WhatsAppComposerDraftMetadata.self, from: data),
               let path = decoded.attachment?.path {
                staging.remove(path)
            }
            defaults.removeObject(forKey: storageKey)
        }
    }

    private func write(_ metadata: WhatsAppComposerDraftMetadata, forKey storageKey: String) {
        if metadata.mentions.isEmpty && metadata.attachment == nil {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(metadata) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
