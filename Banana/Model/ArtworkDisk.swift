import Foundation

/// The filesystem remains authoritative across launches. All index updates and atomic file
/// writes share one lock; eviction sorts only when the disk reaches its high-water mark.
final class ArtworkDisk: @unchecked Sendable {
    private struct Entry { var bytes: Int; var used: Date }
    private let directory: URL
    private let fileLimit: Int
    private let capacity: Int
    private let countLimit: Int
    private let lock = NSLock()
    private var entries = [URL: Entry]()
    private var total = 0
    private var loaded = false
    private var expiry: Date { Date().addingTimeInterval(-60 * 86_400) }

    init(directory: URL, fileLimit: Int, capacity: Int = 128 * 1024 * 1024, countLimit: Int = 4096) {
        self.directory = directory
        self.fileLimit = fileLimit
        self.capacity = capacity
        self.countLimit = countLimit
    }

    func prepare() { lock.withLock { load() } }

    private func load() {
        guard !loaded else { return }
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.fileSizeKey,.contentAccessDateKey,.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        loaded = true
        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true, let bytes = values.fileSize else { continue }
            let used = values.contentAccessDate ?? values.contentModificationDate ?? .distantPast
            entries[file] = Entry(bytes: bytes, used: used)
            total += bytes
            if bytes > fileLimit || used < expiry { remove(file) }
        }
        trim(adding: 0, count: 0)
    }

    private func remove(_ file: URL) {
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) } catch { return }
        }
        if let old = entries.removeValue(forKey: file) { total -= old.bytes }
    }

    private func trim(adding: Int, count: Int) {
        guard total + adding > capacity || entries.count + count > countLimit else { return }
        for (file, _) in entries.sorted(by: { $0.value.used < $1.value.used }) {
            remove(file)
            if total + adding <= capacity * 9 / 10 && entries.count + count <= countLimit * 9 / 10 { break }
        }
    }

    func read(_ file: URL) -> Data? {
        lock.withLock {
            load()
            guard let entry = entries[file] else { return nil }
            guard entry.used >= expiry, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size == entry.bytes, size <= fileLimit, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { remove(file); return nil }
            entries[file]?.used = Date()
            return data
        }
    }

    func write(_ data: Data, to file: URL) {
        lock.withLock {
            load()
            guard loaded, data.count <= min(fileLimit, capacity) else { return }
            if entries[file] != nil { remove(file) }
            trim(adding: data.count, count: 1)
            guard total + data.count <= capacity, entries.count < countLimit else { return }
            do { try data.write(to: file, options: .atomic) } catch { return }
            entries[file] = Entry(bytes: data.count, used: Date())
            total += data.count
        }
    }
}
