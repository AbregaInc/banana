#if !BANANA_PUBLIC
import Foundation
import ImageIO

actor MailSenderImages {
    enum Answer: Equatable, Sendable { case image(String), none, pending }

    struct Service: Sendable {
        var lookup: @Sendable ([String]) async throws -> [String: Answer]
        var bytes: @Sendable (String) async throws -> Data?
    }

    struct Known: Codable, Equatable {
        var image: String?
        var at: Date
    }

    static let gather: Duration = .milliseconds(40)
    static let mostPerAsk = 50
    static let knownFor: TimeInterval = 3 * 86_400
    static let noneFor: TimeInterval = 86_400
    static let failedFor: TimeInterval = 600
    static let pendingRetries = 2

    private let directory: URL
    private let service: Service
    private let now: @Sendable () -> Date
    private let diskLimit: Int
    private let pendingDelay: Duration
    private var known: [String: Known] = [:]
    private var failedAt: [String: Date] = [:]
    private var loaded = false
    private var permissionGeneration: UInt64 = 0
    nonisolated static let permissionsChanged = Notification.Name("MailSenderImagePermissionsChanged")
    private var waiting: [String: [CheckedContinuation<String?, Never>]] = [:]
    private var queued: [String] = []
    private var flushing = false
    private var downloads: [String: Task<Data?, Never>] = [:]
    private var saveScheduled = false

    nonisolated static let memory: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    init(directory: URL, service: Service, diskLimit: Int = 24 * 1024 * 1024, pendingDelay: Duration = .seconds(5),
         now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.service = service
        self.diskLimit = diskLimit
        self.pendingDelay = pendingDelay
        self.now = now
    }

    nonisolated static func key(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    nonisolated static func cached(_ address: String, px: Int) -> CGImage? {
        memory.object(forKey: "\(key(address))#\(px)" as NSString)
    }

    func image(for address: String, px: Int) async -> CGImage? {
        let address = Self.key(address)
        guard address.contains("@") else { return nil }
        if let hit = Self.cached(address, px: px) { return hit }
        let generation = permissionGeneration
        guard let id = await imageID(for: address), !Task.isCancelled,
              let bytes = await data(for: id), !Task.isCancelled else { return nil }
        let image = await MailPictureLoader.shared.image(key: "sender-\(id)", maxPixel: px) { bytes }
        guard generation == permissionGeneration else { return nil }
        if let image { Self.memory.setObject(image, forKey: "\(address)#\(px)" as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }

    func imageID(for address: String) async -> String? {
        loadIfNeeded()
        if let entry = known[address], fresh(entry) { return entry.image }
        if let failed = failedAt[address], now().timeIntervalSince(failed) < Self.failedFor { return known[address]?.image }
        return await withCheckedContinuation { continuation in
            let first = waiting[address] == nil
            waiting[address, default: []].append(continuation)
            if first { queued.append(address) }
            startFlush()
        }
    }

    private func fresh(_ entry: Known) -> Bool {
        now().timeIntervalSince(entry.at) < (entry.image == nil ? Self.noneFor : Self.knownFor)
    }

    private func startFlush() {
        guard !flushing else { return }
        flushing = true
        Task { await flush() }
    }

    private func flush() async {
        try? await Task.sleep(for: Self.gather)
        while !queued.isEmpty {
            let batch = Array(queued.prefix(Self.mostPerAsk))
            queued.removeFirst(batch.count)
            await ask(batch, retriesLeft: Self.pendingRetries)
        }
        flushing = false
    }

    private func ask(_ batch: [String], retriesLeft: Int) async {
        let generation = permissionGeneration
        let answers: [String: Answer]
        do { answers = try await service.lookup(batch) }
        catch {
            if generation != permissionGeneration { await ask(batch, retriesLeft: retriesLeft); return }
            for address in batch { failedAt[address] = now(); settle(address, known[address]?.image) }
            return
        }
        if generation != permissionGeneration { await ask(batch, retriesLeft: retriesLeft); return }
        var pending: [String] = []
        for address in batch {
            switch answers[address] {
            case .image(let id)?: known[address] = Known(image: id, at: now()); settle(address, id)
            case .none?: known[address] = Known(image: nil, at: now()); settle(address, nil)
            case .pending?: pending.append(address)
            case nil: failedAt[address] = now(); settle(address, known[address]?.image)
            }
        }
        scheduleSave()
        guard !pending.isEmpty else { return }
        guard retriesLeft > 0 else {
            for address in pending { failedAt[address] = now(); settle(address, known[address]?.image) }
            return
        }
        Task {
            try? await Task.sleep(for: self.pendingDelay)
            await self.ask(pending, retriesLeft: retriesLeft - 1)
        }
    }

    private func settle(_ address: String, _ id: String?) {
        for continuation in waiting.removeValue(forKey: address) ?? [] { continuation.resume(returning: id) }
    }

    func data(for id: String) async -> Data? {
        guard id.count == 64, id.allSatisfy(\.isHexDigit) else { return nil }
        let file = directory.appending(path: id)
        if let data = try? Data(contentsOf: file) {
            try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path(percentEncoded: false))
            return data
        }
        if let running = downloads[id] { return await running.value }
        let service = self.service
        let directory = self.directory
        let task = Task<Data?, Never> {
            defer { self.downloads[id] = nil }
            guard let data = try? await service.bytes(id) else { return nil }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            self.trimDisk()
            return data
        }
        downloads[id] = task
        return await task.value
    }

    func trimDisk() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.filter { $0.lastPathComponent.count == 64 }.compactMap { url -> (URL, Date, Int)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > diskLimit else { return }
        entries.sort { $0.1 < $1.1 }
        for (url, _, size) in entries where total > diskLimit {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }

    private var indexFile: URL { directory.appending(path: "index.json") }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexFile),
              let saved = try? JSONDecoder().decode([String: Known].self, from: data) else { return }
        known = saved.merging(known) { _, mine in mine }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.save()
        }
    }

    func save() {
        saveScheduled = false
        let kept = known.filter { fresh($0.value) }
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: indexFile, options: .atomic)
    }

    func permissionsDidChange() {
        loadIfNeeded()
        permissionGeneration &+= 1
        known.removeAll(); failedAt.removeAll()
        Self.memory.removeAllObjects()
        save()
    }

    func knownEntry(_ address: String) -> Known? { loadIfNeeded(); return known[Self.key(address)] }
}

#endif
