import Combine
import Foundation

@MainActor
final class AssistantStreamingState: ObservableObject {
    static let shared = AssistantStreamingState()
    @Published private(set) var text = ""
    @Published private(set) var status: String?
    @Published private(set) var conversationID: String?

    private let coalesceNanoseconds: UInt64
    private let now: () -> UInt64
    private var lastPublishNanoseconds: UInt64?
    private var pendingText: String?
    private var pendingConversationID: String?
    private var flushTask: Task<Void, Never>?

    init(
        coalesceNanoseconds: UInt64 = 50_000_000,
        now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.coalesceNanoseconds = coalesceNanoseconds
        self.now = now
    }

    func update(text: String, for conversationID: String?) {
        if pendingText == nil && self.text == text && self.conversationID == conversationID { return }
        if let pending = pendingText, pending == text && pendingConversationID == conversationID { return }
        let current = now()
        let conversationChanged = self.conversationID != nil && conversationID != self.conversationID
        let elapsed = lastPublishNanoseconds.map { current >= $0 ? current - $0 : coalesceNanoseconds } ?? coalesceNanoseconds
        if coalesceNanoseconds == 0 || conversationChanged || (flushTask == nil && elapsed >= coalesceNanoseconds) {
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
            let remaining = coalesceNanoseconds > elapsed ? coalesceNanoseconds - elapsed : 0
            flushTask = Task { [weak self] in
                if remaining > 0 {
                    try? await Task.sleep(nanoseconds: remaining)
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
        lastPublishNanoseconds = nil
        if text.isEmpty && status == nil && conversationID == nil { return }
        text = ""
        status = nil
        conversationID = nil
    }

    private func publish(text: String, conversationID: String?, at timestamp: UInt64) {
        lastPublishNanoseconds = timestamp
        if self.text == text && self.conversationID == conversationID { return }
        self.text = text
        self.conversationID = conversationID
    }
}
