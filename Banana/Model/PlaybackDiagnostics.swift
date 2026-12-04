import Foundation
import AVFoundation

final class PlaybackDiagnostics: @unchecked Sendable {
    static let shared = PlaybackDiagnostics()

    private let queue = DispatchQueue(label: "com.boris.banana.playbacklog", qos: .utility)
    private let maxBytes = 512 * 1024

    static var logURL: URL? {
        AppSupport.directory.appendingPathComponent("playback.log")
    }

    private lazy var stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    func log(_ event: String, _ detail: String = "") {
        let at = Date()
        queue.async { [weak self] in
            guard let self else { return }
            let line = "\(self.stamp.string(from: at))  \(event)\(detail.isEmpty ? "" : "  \(detail)")\n"
            self.append(line)
        }
        Log.wake.notice("playback: \(event, privacy: .public) \(detail, privacy: .public)")
    }

    func logImmediately(_ event: String, _ detail: String = "") {
        let at = Date()
        queue.sync {
            let line = "\(self.stamp.string(from: at))  \(event)\(detail.isEmpty ? "" : "  \(detail)")\n"
            self.append(line, synchronize: true)
        }
        Log.wake.fault("playback: \(event, privacy: .public) \(detail, privacy: .public)")
    }

    private func append(_ line: String, synchronize: Bool = false) {
        guard let url = Self.logURL, let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            if synchronize { try? handle.synchronize() }
        } else {
            try? data.write(to: url, options: synchronize ? .atomic : [])
        }
        trimIfNeeded(url)
    }

    private func trimIfNeeded(_ url: URL) {
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
              size > maxBytes,
              let data = try? Data(contentsOf: url) else { return }
        let tail = data.suffix(maxBytes / 2)
        let start = tail.firstIndex(of: 0x0A).map { tail.index(after: $0) } ?? tail.startIndex
        try? Data(tail[start...]).write(to: url)
    }

    func read() -> String {
        guard let url = Self.logURL, let data = try? Data(contentsOf: url) else { return "(no playback log yet)" }
        return String(data: data, encoding: .utf8) ?? "(unreadable)"
    }

    struct LogSnapshot: Sendable {
        let recentLines: [String]
        let totalLineCount: Int
        let fullText: String
    }

    func snapshot(maxVisibleLines: Int = 250) async -> LogSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                let text: String
                if let url = Self.logURL,
                   let data = try? Data(contentsOf: url),
                   let decoded = String(data: data, encoding: .utf8) {
                    text = decoded
                } else {
                    text = ""
                }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map(String.init)
                continuation.resume(returning: LogSnapshot(
                    recentLines: Array(lines.suffix(maxVisibleLines)),
                    totalLineCount: lines.count,
                    fullText: text))
            }
        }
    }

    func tail(_ count: Int = 200) async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let url = Self.logURL, let handle = try? FileHandle(forReadingFrom: url) else {
                    return continuation.resume(returning: [])
                }
                defer { try? handle.close() }
                let size = (try? handle.seekToEnd()) ?? 0
                let want = UInt64(min(Int(size), count * 400))
                try? handle.seek(toOffset: size - want)
                let data = (try? handle.readToEnd()) ?? Data()
                var lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                if want < size, !lines.isEmpty { lines.removeFirst() }
                continuation.resume(returning: Array(lines.suffix(count)))
            }
        }
    }

    static func personal(_ value: String) -> String { ReportScrubber.mark(value) }

    func clear() {
        guard let url = Self.logURL else { return }
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    private static let aliveKey = "playbackAlive"
    private static let aliveDetailKey = "playbackAliveAt"
    private static let alivePodcastKey = "playbackAlivePodcastID"
    private static let aliveEpisodeKey = "playbackAliveEpisodeID"
    private static let alivePositionKey = "playbackAlivePosition"
    private static let aliveRecordKey = "playbackAliveRecordV2"

    private struct AliveRecord: Codable {
        var podcastID: UUID?
        var episodeID: String?
        var position: Double
        var episode: String
        var updatedAt: Date
    }

    struct InterruptedPlayback {
        let podcastID: UUID?
        let episodeID: String?
        let position: Double
    }

    func noteAlive(playing: Bool, at position: Double, episode: String,
                   podcastID: UUID? = nil, episodeID: String? = nil) {
        let d = UserDefaults.standard
        if playing {
            let record = AliveRecord(
                podcastID: podcastID,
                episodeID: episodeID,
                position: position,
                episode: episode,
                updatedAt: Date())
            if let data = try? JSONEncoder().encode(record) {
                d.set(data, forKey: Self.aliveRecordKey)
            }
            if d.object(forKey: Self.aliveKey) != nil { Self.clearLegacyAliveRecord(d) }
        } else {
            d.removeObject(forKey: Self.aliveRecordKey)
            Self.clearLegacyAliveRecord(d)
        }
    }

    func takeInterruptedPlayback() -> InterruptedPlayback? {
        let d = UserDefaults.standard
        defer {
            d.removeObject(forKey: Self.aliveRecordKey)
            Self.clearLegacyAliveRecord(d)
        }
        if let record = Self.aliveRecord(d) {
            return InterruptedPlayback(
                podcastID: record.podcastID,
                episodeID: record.episodeID,
                position: record.position)
        }
        guard d.bool(forKey: Self.aliveKey) else { return nil }
        let podcastID = d.string(forKey: Self.alivePodcastKey).flatMap(UUID.init(uuidString:))
        return InterruptedPlayback(
            podcastID: podcastID,
            episodeID: d.string(forKey: Self.aliveEpisodeKey),
            position: d.double(forKey: Self.alivePositionKey))
    }

    func noteLaunch() {
        let d = UserDefaults.standard
        let record = Self.aliveRecord(d)
        let diedPlaying = record != nil || d.bool(forKey: Self.aliveKey)
        let detail = record.map { "\"\($0.episode)\" at \(Int($0.position))s" }
            ?? d.string(forKey: Self.aliveDetailKey)
            ?? "?"

        if diedPlaying {
            log("⚠️ PREVIOUS RUN DIED WHILE PLAYING", "\(detail) — no pause/stop was recorded, so the app was killed (crash or out of memory), not paused")
        }
        log("launch", "app started")
    }

    private static func aliveRecord(_ defaults: UserDefaults) -> AliveRecord? {
        guard let data = defaults.data(forKey: aliveRecordKey) else { return nil }
        return try? JSONDecoder().decode(AliveRecord.self, from: data)
    }

    private static func clearLegacyAliveRecord(_ defaults: UserDefaults) {
        guard defaults.object(forKey: aliveKey) != nil
                || defaults.object(forKey: aliveDetailKey) != nil
                || defaults.object(forKey: alivePodcastKey) != nil
                || defaults.object(forKey: aliveEpisodeKey) != nil
                || defaults.object(forKey: alivePositionKey) != nil else { return }
        defaults.removeObject(forKey: aliveKey)
        defaults.removeObject(forKey: aliveDetailKey)
        defaults.removeObject(forKey: alivePodcastKey)
        defaults.removeObject(forKey: aliveEpisodeKey)
        defaults.removeObject(forKey: alivePositionKey)
    }

    static func sessionSummary() -> String {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        let route = s.currentRoute.outputs.map { "\($0.portType.rawValue)" }.joined(separator: ",")
        return "route=[\(route.isEmpty ? "none" : route)] other=\(s.isOtherAudioPlaying)"
        #else
        return "route=[system]"
        #endif
    }
}
