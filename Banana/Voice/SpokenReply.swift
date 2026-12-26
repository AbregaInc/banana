#if BANANA_FEATURE_VOICE
import AVFoundation
import Foundation

enum SpokenFormatter {
    static func plainSpeech(fromMarkdown raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if let fenceRegex = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: []) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = fenceRegex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }
        if let linkRegex = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\((?:https?|mailto):[^)]+\\)", options: []) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = linkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }
        if let urlRegex = try? NSRegularExpression(pattern: "https?://\\S+", options: []) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = urlRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { rawLine -> String in
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                line = String(line.dropFirst(2))
            } else if let bulletMatch = line.range(of: "^\\d+\\.\\s+", options: .regularExpression) {
                line.removeSubrange(bulletMatch)
            }
            if line.hasPrefix("> ") { line = String(line.dropFirst(2)) }
            return line
        }

        var joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
        for marker in ["`", "**", "__", "~~"] {
            joined = joined.replacingOccurrences(of: marker, with: "")
        }
        if let italicRegex = try? NSRegularExpression(pattern: "(?<!\\w)\\*([^*]+)\\*(?!\\w)|(?<!\\w)_([^_]+)_(?!\\w)", options: []) {
            let range = NSRange(joined.startIndex..<joined.endIndex, in: joined)
            joined = italicRegex.stringByReplacingMatches(in: joined, range: range, withTemplate: "$1$2")
        }
        return joined.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct SpokenPreview: Sendable {
    private var sent = ""

    mutating func delta(_ markdown: String) -> String? {
        guard !markdown.isEmpty, !markdown.contains(where: { "`[<*_~".contains($0) }) else { return nil }
        let plain = SpokenFormatter.plainSpeech(fromMarkdown: markdown)
        guard plain.hasPrefix(sent), let boundary = Self.stabilizedSentenceOffset(in: plain),
              boundary > sent.count else { return nil }
        let prefix = String(plain.prefix(boundary))
        let delta = String(prefix.dropFirst(sent.count))
        sent = prefix
        return delta
    }

    func remaining(_ plain: String) -> String? {
        guard !plain.isEmpty, plain != sent.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard plain.hasPrefix(sent) else { return "Correction. " + plain }
        let tail = String(plain.dropFirst(sent.count))
        return tail.isEmpty ? nil : tail
    }

    private static func stabilizedSentenceOffset(in plain: String) -> Int? {
        guard plain.count >= 24 else { return nil }
        var lastBoundary: Int?
        var index = plain.startIndex
        var count = 0
        while index < plain.endIndex {
            let ch = plain[index]
            let next = plain.index(after: index)
            count += 1
            if (ch == "." || ch == "!" || ch == "?"),
               next < plain.endIndex,
               plain[next].isWhitespace,
               count >= 24 {
                lastBoundary = count + 1
            }
            index = next
        }
        return lastBoundary
    }
}

struct SpokenChunker: Sendable {
    private static let nonTerminalAbbreviations: Set<String> = [
        "dr.", "mr.", "mrs.", "ms.", "prof.", "sr.", "jr.", "st.", "vs.",
        "e.g.", "i.e.", "jan.", "feb.", "mar.", "apr.", "aug.", "sep.",
        "sept.", "oct.", "nov.", "dec."
    ]
    private static let terminalCapableAbbreviations: Set<String> = [
        "a.m.", "p.m.", "etc.", "u.s."
    ]
    private var buffer = ""
    private var acceptedScalarCount = 0

    mutating func push(_ delta: String) -> [String] {
        guard !delta.isEmpty else { return [] }
        buffer.append(delta)
        return extractReadySentences(flushing: false)
    }

    mutating func pushCumulative(_ fullText: String) -> [String] {
        guard fullText.count > acceptedScalarCount else { return [] }
        let start = fullText.index(fullText.startIndex, offsetBy: acceptedScalarCount)
        let delta = String(fullText[start...])
        acceptedScalarCount = fullText.count
        return push(delta)
    }

    mutating func finish(remaining: String?) -> [String] {
        let next = push(remaining ?? "")
        return next + flush()
    }

    mutating func flush() -> [String] {
        let ready = extractReadySentences(flushing: true)
        let remainder = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return remainder.isEmpty ? ready : ready + [remainder]
    }

    private mutating func extractReadySentences(flushing: Bool) -> [String] {
        var emitted: [String] = []
        while let splitIndex = nextSentenceBoundary(in: buffer, flushing: flushing) {
            let chunk = String(buffer[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(buffer[splitIndex...])
            if let firstNonSpace = buffer.firstIndex(where: { !$0.isWhitespace }) {
                buffer = String(buffer[firstNonSpace...])
            } else {
                buffer = ""
            }
            if !chunk.isEmpty {
                emitted.append(chunk)
            }
        }
        return emitted
    }

    private func nextSentenceBoundary(in text: String, flushing: Bool) -> String.Index? {
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            let next = text.index(after: idx)
            if ch == "\n" {
                let candidate = String(text[..<idx]).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { return next }
            }
            if ch == "." || ch == "!" || ch == "?" {
                let hasWhitespaceAfter = next < text.endIndex && text[next].isWhitespace
                if !hasWhitespaceAfter && !(flushing && next == text.endIndex) {
                    idx = next
                    continue
                }
                if ch == "." {
                    let prevIndex = idx > text.startIndex ? text.index(before: idx) : nil
                    if let prevIndex, prevIndex < idx, text[prevIndex].isNumber,
                       next < text.endIndex, text[next].isNumber {
                        idx = next
                        continue
                    }
                    let token = trailingWord(in: text[...idx]).lowercased()
                    if Self.nonTerminalAbbreviations.contains(token) {
                        idx = next
                        continue
                    }
                    if Self.terminalCapableAbbreviations.contains(token) {
                        let afterSpace = text[next...].first(where: { !$0.isWhitespace })
                        if let afterSpace, afterSpace.isLowercase {
                            idx = next
                            continue
                        }
                    }
                }
                let candidate = String(text[..<next]).trimmingCharacters(in: .whitespaces)
                if ch != "." || candidate.count >= 24 || flushing {
                    return next
                }
            }
            idx = next
        }
        return nil
    }

    private func trailingWord(in slice: Substring) -> String {
        var start = slice.endIndex
        while start > slice.startIndex {
            let prev = slice.index(before: start)
            let c = slice[prev]
            if c.isWhitespace || c == "(" || c == "\"" || c == "“" { break }
            start = prev
        }
        return String(slice[start...])
    }
}

@MainActor
protocol VoiceSpeechPlayer: AnyObject {
    func enqueue(_ raw: String)
    func finishStream() async throws
    func stop()
}

@MainActor
final class StreamingSpeaker: NSObject, AVSpeechSynthesizerDelegate, VoiceSpeechPlayer {
    var onFirstSpeech: ((Int) -> Void)?
    private var enqueuedAt: ContinuousClock.Instant?
    private var began = false
    private let synthesizer = AVSpeechSynthesizer()
    private var queuedCount = 0
    private var streamEnded = false
    private var waiting: CheckedContinuation<Void, Error>?
    private var cancelled = false

    private static var silentTestMode: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BANANA_TEST_DICTATION"] != nil
            || env["BANANA_TEST_AUDIO"] != nil
            || env["BANANA_TEST_AUDIO_QUEUE"] != nil
            || env["BANANA_SILENT_TTS"] != nil
    }

    override init() {
        super.init()
        #if os(iOS)
        synthesizer.usesApplicationAudioSession = false
        #endif
        synthesizer.delegate = self
    }

    func enqueue(_ raw: String) {
        let cleaned = SpokenFormatter.plainSpeech(fromMarkdown: raw)
        guard !cleaned.isEmpty, !cancelled else { return }
        queuedCount += 1
        let utterance = AVSpeechUtterance(string: cleaned)
        if Self.silentTestMode {
            utterance.volume = 0
            utterance.rate = 0.62
        }
        if enqueuedAt == nil { enqueuedAt = .now }
        synthesizer.speak(utterance)
    }

    func finishStream() async throws {
        streamEnded = true
        if cancelled { throw VoiceFailure.interrupted }
        if queuedCount == 0 { return }
        try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
        }
    }

    func say(_ text: String) async throws {
        enqueue(text)
        try await finishStream()
    }

    func stop() {
        cancelled = true
        queuedCount = 0
        synthesizer.stopSpeaking(at: .immediate)
        waiting?.resume(throwing: VoiceFailure.interrupted)
        waiting = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let started = ContinuousClock.now
        Task { @MainActor in
            guard !self.began, let first = self.enqueuedAt, !self.cancelled else { return }
            self.began = true
            let elapsed = first.duration(to: started).components
            self.onFirstSpeech?(Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard !self.cancelled else { return }
            self.queuedCount = max(0, self.queuedCount - 1)
            if self.streamEnded && self.queuedCount == 0 {
                self.waiting?.resume()
                self.waiting = nil
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.queuedCount = 0
            self.waiting?.resume(throwing: VoiceFailure.interrupted)
            self.waiting = nil
        }
    }

    static func renderToWAV(_ text: String, to url: URL) async throws {
        let cleaned = SpokenFormatter.plainSpeech(fromMarkdown: text)
        guard !cleaned.isEmpty else { throw VoiceFailure.empty }
        try? FileManager.default.removeItem(at: url)
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.volume = 1
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class WriteState: @unchecked Sendable {
                var audioFile: AVAudioFile?
                var finished = false
            }
            let state = WriteState()
            let lock = NSLock()
            synthesizer.write(utterance) { buffer in
                lock.lock()
                defer { lock.unlock() }
                guard !state.finished else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer else {
                    state.audioFile = nil
                    state.finished = true
                    continuation.resume()
                    return
                }
                if pcm.frameLength == 0 {
                    state.audioFile = nil
                    state.finished = true
                    continuation.resume()
                    return
                }
                do {
                    if state.audioFile == nil {
                        state.audioFile = try AVAudioFile(
                            forWriting: url,
                            settings: pcm.format.settings,
                            commonFormat: pcm.format.commonFormat,
                            interleaved: pcm.format.isInterleaved
                        )
                    }
                    try state.audioFile?.write(from: pcm)
                } catch {
                    state.audioFile = nil
                    state.finished = true
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
#endif
