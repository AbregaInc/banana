import Combine
import Foundation

@MainActor
final class AssistantStreamingState: ObservableObject {
    static let shared = AssistantStreamingState()
    @Published private(set) var text = ""
    @Published private(set) var status: String?
    @Published private(set) var conversationID: String?

    private let coalesceDuration: Duration
    private let now: () -> ContinuousClock.Instant
    private var lastPublishTime: ContinuousClock.Instant?
    private var pendingText: String?
    private var pendingConversationID: String?
    private var flushTask: Task<Void, Never>?

    init(
        coalesceDuration: Duration = .milliseconds(50),
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.coalesceDuration = coalesceDuration
        self.now = now
    }

    func update(text: String, for conversationID: String?) {
        if pendingText == nil && self.text == text && self.conversationID == conversationID { return }
        if let pending = pendingText, pending == text && pendingConversationID == conversationID { return }
        let current = now()
        let conversationChanged = self.conversationID != nil && conversationID != self.conversationID
        let elapsed = lastPublishTime.map { current >= $0 ? $0.duration(to: current) : coalesceDuration } ?? coalesceDuration
        if coalesceDuration <= .zero || conversationChanged || (flushTask == nil && elapsed >= coalesceDuration) {
            flushTask?.cancel()
            flushTask = nil
            pendingText = nil
            pendingConversationID = nil
            publish(text: text, conversationID: conversationID, at: current)
            return
        }
        pendingText = text
        pendingConversationID = conversationID
        if flushTask == nil {
            let remaining = coalesceDuration > elapsed ? coalesceDuration - elapsed : .zero
            flushTask = Task { [weak self] in
                if remaining > .zero {
                    try? await Task.sleep(for: remaining)
                }
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard let nextText = pendingText else { return }
        let nextConversationID = pendingConversationID
        pendingText = nil
        pendingConversationID = nil
        publish(text: nextText, conversationID: nextConversationID, at: now())
    }

    func updateStatus(_ status: String?, for conversationID: String?) {
        let normalized = (status?.isEmpty == false) ? status : nil
        if self.status == normalized && self.conversationID == conversationID { return }
        self.status = normalized
        self.conversationID = conversationID
    }

    func clear() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = nil
        pendingConversationID = nil
        lastPublishTime = nil
        if text.isEmpty && status == nil && conversationID == nil { return }
        text = ""
        status = nil
        conversationID = nil
    }

    private func publish(text: String, conversationID: String?, at timestamp: ContinuousClock.Instant) {
        lastPublishTime = timestamp
        if self.text == text && self.conversationID == conversationID { return }
        self.text = text
        self.conversationID = conversationID
    }
}
