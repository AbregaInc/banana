import Foundation
#if os(iOS)
import UIKit
#endif

struct AssistantStreamingParagraphs: Equatable {
    let completed: [String]
    let tail: String

    static func split(_ text: String) -> AssistantStreamingParagraphs {
        guard !text.isEmpty else {
            return AssistantStreamingParagraphs(completed: [], tail: "")
        }
        let parts = text.components(separatedBy: "\n\n")
        guard parts.count > 1 else {
            return AssistantStreamingParagraphs(completed: [], tail: text)
        }
        let completed = parts.dropLast().filter { !$0.isEmpty }
        let tail = parts.last ?? ""
        return AssistantStreamingParagraphs(completed: completed, tail: tail)
    }
}

final class AssistantMarkdownCache {
    static let shared = AssistantMarkdownCache()

    private final class Entry {
        let value: AttributedString

        init(_ value: AttributedString) {
            self.value = value
        }
    }

    let countLimit: Int
    let totalCostLimit: Int

    private let cache = NSCache<NSString, Entry>()
    private let lock = NSLock()
    private var storedParseCount = 0
    private var pressureSource: DispatchSourceMemoryPressure?
    #if os(iOS)
    private var memoryWarningObserver: NSObjectProtocol?
    #endif

    var parseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedParseCount
    }

    init(
        countLimit: Int = 256,
        totalCostLimit: Int = 2 * 1024 * 1024,
        observeMemoryPressure: Bool = true
    ) {
        self.countLimit = countLimit
        self.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        if observeMemoryPressure {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self] in
                self?.handleMemoryPressure()
            }
            source.resume()
            pressureSource = source
            #if os(iOS)
            memoryWarningObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.handleMemoryPressure()
            }
            #endif
        }
    }

    deinit {
        pressureSource?.cancel()
        #if os(iOS)
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    static func parseUncached(_ text: String) -> AttributedString {
        let styled = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )).map(LinkPolicy.filtered)
        return styled ?? AttributedString(text)
    }

    func attributedString(for text: String) -> AttributedString {
        let key = text as NSString
        if let cached = cache.object(forKey: key) {
            return cached.value
        }
        let parsed = Self.parseUncached(text)
        lock.lock()
        storedParseCount += 1
        lock.unlock()
        let cost = max(1, text.utf8.count)
        if totalCostLimit == 0 || cost <= totalCostLimit {
            cache.setObject(Entry(parsed), forKey: key, cost: cost)
        }
        return parsed
    }

    func renderUncached(_ text: String) -> AttributedString {
        lock.lock()
        storedParseCount += 1
        lock.unlock()
        return Self.parseUncached(text)
    }

    func handleMemoryPressure() {
        removeAll()
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    func resetMetrics() {
        lock.lock()
        storedParseCount = 0
        lock.unlock()
    }
}
