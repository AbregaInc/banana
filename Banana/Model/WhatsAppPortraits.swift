#if (BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED) || BANANA_WHATSAPP_ARCHIVE_TESTS
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WhatsAppPortrait {
    static let operation = "whatsapp.hub.portrait.v1"
    static let maxReplyBytes = 2_500_000

    enum Failure: Error { case declined }

    struct Request: Codable, Equatable, Sendable {
        var jid: String
        var full: Bool
        var known: String?
    }

    struct Reply: Codable, Equatable, Sendable {
        enum Status: String, Codable, Sendable { case image, unchanged, none, unavailable }

        var status: Status
        var ownerJID: String
        var full: Bool
        var identity: String?
        var version: String?
        var modifiedMS: Int64?
        var mimeType: String?
        var dataBase64: String?
    }

    static func declined(_ error: Error, incompatible: String) -> Bool {
        error.localizedDescription == incompatible
    }

    static func version(of bytes: Data) -> String {
        SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func fileName(identity: String, full: Bool) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + (full ? ".full" : ".thumb")
    }

    static func reply(saved bytes: Data, identity: String, modified: Date, full: Bool, owner: String,
                      known: String?, maxBytes: Int = maxReplyBytes) -> Reply {
        let version = version(of: bytes)
        let modifiedMS = Int64((modified.timeIntervalSince1970 * 1_000).rounded())
        if known == version {
            return Reply(status: .unchanged, ownerJID: owner, full: full, identity: identity, version: version, modifiedMS: modifiedMS)
        }
        guard let sent = bounded(bytes, maxBytes: maxBytes) else {
            return Reply(status: .unavailable, ownerJID: owner, full: full, identity: identity)
        }
        return Reply(status: .image, ownerJID: owner, full: full, identity: identity, version: version, modifiedMS: modifiedMS,
                     mimeType: sent.mimeType, dataBase64: sent.bytes.base64EncodedString())
    }

    static func bounded(_ raw: Data, maxBytes: Int) -> (bytes: Data, mimeType: String)? {
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        if raw.count <= maxBytes {
            let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.preferredMIMEType }
            return (raw, type ?? "application/octet-stream")
        }
        for maxPixel in [1280, 960, 640, 320] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ] as CFDictionary) else { return nil }
            for quality in [0.8, 0.6, 0.4] {
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(destination), output.length <= maxBytes { return (output as Data, "image/jpeg") }
            }
        }
        return nil
    }

    static func decode(_ data: Data, full: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: full ? 1280 : 96
        ] as CFDictionary)
    }
}

enum WhatsAppPortraitBatch {
    static let operation = "whatsapp.hub.portraits.v1"
    static let maxPeople = 64

    struct Ask: Codable, Equatable, Sendable {
        var jid: String
        var known: String?
    }

    struct Request: Codable, Equatable, Sendable {
        var people: [Ask]
    }

    struct Answer: Codable, Equatable, Sendable {
        var jid: String
        var portrait: WhatsAppPortrait.Reply
    }

    struct Reply: Codable, Equatable, Sendable {
        var answers: [Answer]
    }

    struct Saved: Sendable {
        var identity: String
        var bytes: Data
        var modified: Date
    }

    static func reply(owner: String, asks: [Ask], maxBytes: Int = WhatsAppPortrait.maxReplyBytes, saved: (String) -> Saved?) -> Reply {
        var answers: [Answer] = []
        var size = 0
        var seen = Set<String>()
        for ask in asks.prefix(maxPeople) where seen.insert(ask.jid).inserted {
            guard let held = saved(ask.jid) else {
                answers.append(Answer(jid: ask.jid, portrait: .init(status: .unavailable, ownerJID: owner, full: false)))
                continue
            }
            let portrait = WhatsAppPortrait.reply(saved: held.bytes, identity: held.identity, modified: held.modified, full: false,
                                                  owner: owner, known: ask.known, maxBytes: maxBytes)
            let bytes = portrait.dataBase64?.utf8.count ?? 0
            if size + bytes > maxBytes, size > 0 { break }
            size += bytes
            answers.append(Answer(jid: ask.jid, portrait: portrait))
        }
        return Reply(answers: answers)
    }

    static func line(asked: Int, saved: Int, pending: Int, duration: Duration, total: Int) -> String {
        "portraits: \(asked) asked, \(saved) saved, \(pending) pending in \(WhatsAppSyncJournal.milliseconds(duration)) ms, \(total) saved in all"
    }
}

actor WhatsAppPortraitStore {
    struct Policy: Sendable {
        var refresh: TimeInterval = 86_400
        var memory: TimeInterval = 900
        var absent: TimeInterval = 900
        var unavailable: TimeInterval = 60
        var declined: TimeInterval = 3_600
        var lanes = 2
        var refreshBacklog = 32
        var thumbnails = 256
        var fullSize = 4
    }

    typealias Fetch = @Sendable (WhatsAppPortrait.Request) async throws -> WhatsAppPortrait.Reply
    typealias FetchMany = @Sendable (WhatsAppPortraitBatch.Request) async throws -> WhatsAppPortraitBatch.Reply
    typealias Report = @Sendable (String) -> Void

    struct Prefetch: Equatable, Sendable {
        var asked = 0
        var saved = 0
        var pending = 0
        var requests = 0
    }

    private struct Entry: Codable {
        var version: String?
        var checked: TimeInterval
        var absent = false
    }

    private struct Saved {
        let image: CGImage
        let file: String
        let version: String?
        let checked: TimeInterval
    }

    private struct Job {
        let owner: String
        let identities: [String]
        let full: Bool
        var saved: Saved?
        var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
        var started = false
    }

    private final class Held {
        let image: CGImage?
        let expires: Date
        init(_ image: CGImage?, _ expires: Date) {
            self.image = image
            self.expires = expires
        }
    }

    private final class Memory: @unchecked Sendable {
        let thumbnails = NSCache<NSString, Held>()
        let fullSize = NSCache<NSString, Held>()

        func held(_ key: String, full: Bool) -> Held? {
            (full ? fullSize : thumbnails).object(forKey: key as NSString)
        }

        func hold(_ image: CGImage?, _ key: String, full: Bool, until: Date) {
            (full ? fullSize : thumbnails).setObject(Held(image, until), forKey: key as NSString)
        }

        func empty() {
            thumbnails.removeAllObjects()
            fullSize.removeAllObjects()
        }
    }

    private let directory: URL
    private let policy: Policy
    private let clock: @Sendable () -> Date
    private let fetch: Fetch
    private let fetchMany: FetchMany?
    private let report: Report?
    private let memory = Memory()
    private var index: [String: Entry]?
    private var jobs: [String: Job] = [:]
    private var waiting: [String] = []
    private var refreshing: [String] = []
    private var running = 0
    private var transport = OperationBackoff()
    private var declinedUntil = Date.distantPast
    private var batchDeclinedUntil = Date.distantPast
    private var failures = 0
    private var attempted: [String: Date] = [:]

    init(directory: URL, policy: Policy = Policy(), clock: @escaping @Sendable () -> Date = { Date() },
         report: Report? = nil, fetchMany: FetchMany? = nil, fetch: @escaping Fetch) {
        self.directory = directory
        self.policy = policy
        self.clock = clock
        self.report = report
        self.fetchMany = fetchMany
        self.fetch = fetch
        memory.thumbnails.countLimit = policy.thumbnails
        memory.fullSize.countLimit = policy.fullSize
    }

    static func key(owner: String, identities: [String], full: Bool) -> String {
        owner + "\n" + identities.joined(separator: ",") + (full ? "\nfull" : "\nthumb")
    }

    nonisolated func cached(owner: String, identities: [String], full: Bool) -> CGImage? {
        memory.held(Self.key(owner: owner, identities: identities, full: full), full: full)?.image
    }

    func image(owner: String, identities: [String], full: Bool, savedOnly: Bool = false) async -> CGImage? {
        guard !owner.isEmpty, let primary = identities.first, !primary.isEmpty else { return nil }
        let key = Self.key(owner: owner, identities: identities, full: full)
        let now = clock()
        if let held = memory.held(key, full: full), held.expires > now { return held.image }
        let saved = saved(owner: owner, identities: identities, full: full)
        if let saved, now.timeIntervalSince1970 - saved.checked < policy.refresh {
            let fresh = Date(timeIntervalSince1970: saved.checked + policy.refresh)
            memory.hold(saved.image, key, full: full, until: min(fresh, now.addingTimeInterval(policy.memory)))
            return saved.image
        }
        if saved == nil, let entry = entries()[file(owner: owner, identity: primary, full: full)], entry.absent {
            let until = Date(timeIntervalSince1970: entry.checked + policy.absent)
            if until > now {
                memory.hold(nil, key, full: full, until: until)
                return nil
            }
        }
        let retry = attempted[key].map { $0.addingTimeInterval(saved == nil ? policy.unavailable : policy.memory) } ?? .distantPast
        if savedOnly || retry > now || declinedUntil > now || transport.remaining(at: now) != nil {
            if let saved { memory.hold(saved.image, key, full: full, until: now.addingTimeInterval(policy.unavailable)) }
            return saved?.image
        }
        if let saved {
            if jobs[key] == nil {
                jobs[key] = Job(owner: owner, identities: identities, full: full, saved: saved)
                refreshing.append(key)
                while refreshing.count > policy.refreshBacklog { jobs[refreshing.removeFirst()] = nil }
                pump()
            }
            memory.hold(saved.image, key, full: full, until: now.addingTimeInterval(policy.memory))
            return saved.image
        }
        if Task.isCancelled { return nil }
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if jobs[key] == nil {
                    jobs[key] = Job(owner: owner, identities: identities, full: full)
                    waiting.append(key)
                }
                jobs[key]?.waiters[waiter] = continuation
                pump()
            }
        } onCancel: {
            Task { await self.abandon(key, waiter) }
        }
    }

    func prefetch(owner: String, people: [[String]]) async -> Prefetch {
        var outcome = Prefetch()
        guard let fetchMany, !owner.isEmpty else { return outcome }
        let began = clock()
        var listed = Set<String>()
        var wanted: [(key: String, job: Job)] = []
        for identities in people {
            guard let primary = identities.first, !primary.isEmpty else { continue }
            let key = Self.key(owner: owner, identities: identities, full: false)
            guard listed.insert(key).inserted, jobs[key] == nil else { continue }
            if let held = memory.held(key, full: false), held.expires > began { continue }
            let saved = saved(owner: owner, identities: identities, full: false)
            if let saved, began.timeIntervalSince1970 - saved.checked < policy.refresh { continue }
            if saved == nil, let entry = entries()[file(owner: owner, identity: primary, full: false)], entry.absent,
               entry.checked + policy.absent > began.timeIntervalSince1970 { continue }
            if let last = attempted[key], last.addingTimeInterval(saved == nil ? policy.unavailable : policy.memory) > began { continue }
            wanted.append((key, Job(owner: owner, identities: identities, full: false, saved: saved)))
        }
        while !wanted.isEmpty {
            let now = clock()
            guard batchDeclinedUntil <= now, transport.remaining(at: now) == nil else { break }
            let chunk = Array(wanted.prefix(WhatsAppPortraitBatch.maxPeople))
            let asks = chunk.map { WhatsAppPortraitBatch.Ask(jid: $0.job.identities[0], known: $0.job.saved?.version) }
            let asked = ContinuousClock.now
            var answered = Set<String>()
            var round = Prefetch()
            do {
                let reply = try await fetchMany(.init(people: asks))
                succeeded()
                for answer in reply.answers {
                    guard let item = chunk.first(where: { $0.job.identities[0] == answer.jid }),
                          answered.insert(item.key).inserted else { continue }
                    attempted[item.key] = now
                    _ = adopt(answer.portrait, for: item.job, key: item.key)
                    if answer.portrait.status == .image { round.saved += 1 }
                    if answer.portrait.status == .unavailable { round.pending += 1 }
                }
            } catch WhatsAppPortrait.Failure.declined {
                batchDeclinedUntil = clock().addingTimeInterval(policy.declined)
                break
            } catch {
                if !ReachabilityJournal.saysNothing(error) { failed() }
                break
            }
            outcome.requests += 1
            outcome.asked += answered.count
            outcome.saved += round.saved
            outcome.pending += round.pending
            report?(WhatsAppPortraitBatch.line(asked: answered.count, saved: round.saved, pending: round.pending,
                                               duration: asked.duration(to: .now), total: savedCount))
            guard !answered.isEmpty else { break }
            wanted.removeAll { answered.contains($0.key) }
        }
        return outcome
    }

    private func succeeded() {
        failures = 0
        transport.accepted()
    }

    private func failed() {
        failures += 1
        if failures > 1 { transport.refused(at: clock()) }
    }

    func resume() {
        failures = 0
        transport.accepted()
        declinedUntil = .distantPast
        batchDeclinedUntil = .distantPast
        attempted.removeAll()
    }

    func reset() {
        let pending = jobs.values.flatMap { $0.waiters.values }
        jobs.removeAll()
        waiting.removeAll()
        refreshing.removeAll()
        attempted.removeAll()
        failures = 0
        transport.accepted()
        declinedUntil = .distantPast
        batchDeclinedUntil = .distantPast
        index = nil
        memory.empty()
        try? FileManager.default.removeItem(at: directory)
        for continuation in pending { continuation.resume(returning: nil) }
    }

    private func abandon(_ key: String, _ waiter: UUID) {
        guard let continuation = jobs[key]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: nil)
        guard let job = jobs[key], job.waiters.isEmpty, !job.started, job.saved == nil else { return }
        jobs[key] = nil
        waiting.removeAll { $0 == key }
    }

    private func pump() {
        while running < policy.lanes {
            let key: String
            if !waiting.isEmpty { key = waiting.removeFirst() }
            else if !refreshing.isEmpty { key = refreshing.removeFirst() }
            else { return }
            guard jobs[key] != nil else { continue }
            jobs[key]?.started = true
            running += 1
            Task { await self.run(key) }
        }
    }

    private func run(_ key: String) async {
        var outcome: CGImage?
        if let job = jobs[key] {
            outcome = job.saved?.image
            let now = clock()
            if declinedUntil <= now, transport.remaining(at: now) == nil {
                attempted[key] = now
                if attempted.count > 4 * policy.thumbnails {
                    attempted = attempted.filter { $0.value.addingTimeInterval(policy.memory) > now }
                }
                let asked = ContinuousClock.now
                var result = "failed"
                do {
                    let reply = try await fetch(.init(jid: job.identities[0], full: job.full, known: job.saved?.version))
                    succeeded()
                    outcome = adopt(reply, for: job, key: key)
                    result = reply.status.rawValue
                } catch WhatsAppPortrait.Failure.declined {
                    declinedUntil = clock().addingTimeInterval(policy.declined)
                    result = "declined"
                } catch {
                    if ReachabilityJournal.saysNothing(error) {
                        attempted[key] = nil
                        result = "cancelled"
                    } else {
                        failed()
                    }
                }
                report?(WhatsAppSyncJournal.portrait(outcome: result, duration: asked.duration(to: .now), saved: savedCount))
            }
        }
        let finished = jobs.removeValue(forKey: key)
        running -= 1
        for continuation in (finished?.waiters ?? [:]).values { continuation.resume(returning: outcome) }
        pump()
    }

    private func adopt(_ reply: WhatsAppPortrait.Reply, for job: Job, key: String) -> CGImage? {
        let now = clock()
        let retry = now.addingTimeInterval(policy.unavailable)
        guard reply.ownerJID == job.owner, reply.full == job.full else {
            memory.hold(job.saved?.image, key, full: job.full, until: retry)
            return job.saved?.image
        }
        switch reply.status {
        case .image:
            guard let encoded = reply.dataBase64, let bytes = Data(base64Encoded: encoded), !bytes.isEmpty,
                  bytes.count <= WhatsAppPortrait.maxReplyBytes, let image = WhatsAppPortrait.decode(bytes, full: job.full) else {
                memory.hold(job.saved?.image, key, full: job.full, until: retry)
                return job.saved?.image
            }
            let identity = reply.identity.flatMap { job.identities.contains($0) ? $0 : nil } ?? job.identities[0]
            let name = file(owner: job.owner, identity: identity, full: job.full)
            prepareDirectory()
            guard (try? bytes.write(to: directory.appending(path: name), options: .atomic)) != nil else {
                memory.hold(image, key, full: job.full, until: retry)
                return image
            }
            var entries = entries()
            for other in job.identities where entries[file(owner: job.owner, identity: other, full: job.full)]?.absent == true {
                entries[file(owner: job.owner, identity: other, full: job.full)] = nil
            }
            entries[name] = Entry(version: reply.version ?? WhatsAppPortrait.version(of: bytes), checked: now.timeIntervalSince1970)
            save(entries)
            memory.hold(image, key, full: job.full, until: now.addingTimeInterval(policy.memory))
            return image
        case .unchanged, .none:
            if let saved = job.saved {
                var entries = entries()
                entries[saved.file] = Entry(version: saved.version, checked: now.timeIntervalSince1970)
                save(entries)
                memory.hold(saved.image, key, full: job.full, until: now.addingTimeInterval(policy.memory))
                return saved.image
            }
            guard reply.status == .none else {
                memory.hold(nil, key, full: job.full, until: retry)
                return nil
            }
            var entries = entries()
            entries[file(owner: job.owner, identity: job.identities[0], full: job.full)] = Entry(checked: now.timeIntervalSince1970, absent: true)
            save(entries)
            memory.hold(nil, key, full: job.full, until: now.addingTimeInterval(policy.absent))
            return nil
        case .unavailable:
            memory.hold(job.saved?.image, key, full: job.full, until: retry)
            return job.saved?.image
        }
    }

    var savedCount: Int {
        entries().values.reduce(0) { $0 + ($1.absent ? 0 : 1) }
    }

    private func file(owner: String, identity: String, full: Bool) -> String {
        WhatsAppPortrait.fileName(identity: owner + "\n" + identity, full: full)
    }

    private func saved(owner: String, identities: [String], full: Bool) -> Saved? {
        let entries = entries()
        for identity in identities {
            let name = file(owner: owner, identity: identity, full: full)
            guard let entry = entries[name], !entry.absent,
                  let data = try? Data(contentsOf: directory.appending(path: name)),
                  let image = WhatsAppPortrait.decode(data, full: full) else { continue }
            return Saved(image: image, file: name, version: entry.version, checked: entry.checked)
        }
        return nil
    }

    private func entries() -> [String: Entry] {
        if let index { return index }
        let loaded = (try? Data(contentsOf: directory.appending(path: "index.json")))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        index = loaded
        return loaded
    }

    private func save(_ entries: [String: Entry]) {
        index = entries
        prepareDirectory()
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: directory.appending(path: "index.json"), options: .atomic)
        }
    }

    private func prepareDirectory() {
        var folder = directory
        guard !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }
}
#endif
