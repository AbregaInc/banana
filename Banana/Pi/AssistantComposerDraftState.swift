import Combine
import Foundation

@MainActor
final class AssistantComposerDraftState: ObservableObject {
    @Published private(set) var draft = ""
    @Published private(set) var incomingDraft: String?
    @Published private(set) var pendingQuestion: String?

    private let defaults: UserDefaults
    private let debounceNanoseconds: UInt64
    private let writeDraft: (String, String) -> Void
    private var currentDraftKey = ""
    private var pendingWrite: (key: String, value: String)?
    private var persistTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        debounceNanoseconds: UInt64 = 350_000_000,
        writeDraft: ((String, String) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.debounceNanoseconds = debounceNanoseconds
        self.writeDraft = writeDraft ?? { value, key in
            defaults.set(value, forKey: key)
        }
    }

    var text: String { incomingDraft ?? pendingQuestion ?? draft }
    var hasText: Bool { !text.isEmpty }
    var hasPendingWrite: Bool { pendingWrite != nil }

    static func draftKey(legacyKey: String, selected: String?) -> String {
        guard let selected else { return legacyKey }
        return AssistantHistoryFiles.draftKey(legacyKey, conversation: selected)
    }

    func updateText(_ value: String) {
        if incomingDraft != nil || pendingQuestion != nil {
            if pendingQuestion != nil { pendingQuestion = nil }
            if incomingDraft != value { incomingDraft = value }
        } else {
            guard draft != value else { return }
            draft = value
            schedulePersist(value, forKey: currentDraftKey)
        }
    }

    func setIncomingDraft(_ value: String?) {
        if incomingDraft != value { incomingDraft = value }
    }

    func setPendingQuestion(_ value: String?) {
        if pendingQuestion != value { pendingQuestion = value }
    }

    func takePendingQuestion() -> String? {
        guard let question = pendingQuestion else { return nil }
        pendingQuestion = nil
        return question
    }

    func restoreDraft(legacyKey: String, selected: String?) {
        let key = Self.draftKey(legacyKey: legacyKey, selected: selected)
        if pendingWrite?.key != key {
            flushPendingWrite()
        } else {
            discardPendingWrite()
        }
        currentDraftKey = key
        if selected != nil, let legacy = defaults.string(forKey: legacyKey) {
            if defaults.string(forKey: key) == nil { writeDraft(legacy, key) }
            defaults.removeObject(forKey: legacyKey)
        }
        let restored = defaults.string(forKey: key) ?? ""
        if draft != restored { draft = restored }
    }

    func reset(legacyKey: String, selected: String?) {
        if incomingDraft != nil { incomingDraft = nil }
        if pendingQuestion != nil { pendingQuestion = nil }
        restoreDraft(legacyKey: legacyKey, selected: selected)
    }

    @discardableResult
    func clearAfterSend(matching original: String) -> Bool {
        guard text == original else { return false }
        if incomingDraft != nil {
            incomingDraft = nil
        } else {
            discardPendingWrite()
            if !draft.isEmpty { draft = "" }
            if !currentDraftKey.isEmpty { writeDraft("", currentDraftKey) }
        }
        return true
    }

    func flushPendingWrite() {
        persistTask?.cancel()
        persistTask = nil
        guard let pending = pendingWrite else { return }
        pendingWrite = nil
        writeDraft(pending.value, pending.key)
    }

    func discardPendingWrite() {
        persistTask?.cancel()
        persistTask = nil
        pendingWrite = nil
    }

    private func schedulePersist(_ value: String, forKey key: String) {
        guard !key.isEmpty else { return }
        pendingWrite = (key: key, value: value)
        persistTask?.cancel()
        let delay = debounceNanoseconds
        persistTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            self?.flushPendingWrite()
        }
    }
}
