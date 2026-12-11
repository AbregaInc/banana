#if os(macOS) && BANANA_AI && !BANANA_PUBLIC
import AppKit
import Foundation
import Combine
import os

@MainActor
final class MailOvernightDraftScheduler: ObservableObject {
    static let shared = MailOvernightDraftScheduler()
    private let defaults: UserDefaults
    private let suiteName: String?
    private let clock: @Sendable () -> Date
    private let progressKey = "mailOvernightDraftProgress"
    @Published private(set) var enabled: Bool
    @Published private(set) var disabledAccounts: Set<String>
    private var started = false
    private var timer: Task<Void, Never>?
    private var batch: Task<Void, Never>?
    private var wake: NSObjectProtocol?

    init(suiteName: String? = nil, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.suiteName = suiteName
        defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.clock = clock
        let prefs = MailOvernightDraftPreferences.read(from: defaults)
        enabled = prefs.enabled
        disabledAccounts = prefs.disabledAccounts
    }

    func isEnabled(for account: String) -> Bool {
        MailOvernightDraftPreferences(enabled: enabled, disabledAccounts: disabledAccounts).isEnabled(for: account)
    }

    func setEnabled(_ on: Bool) {
        var prefs = MailOvernightDraftPreferences(enabled: enabled, disabledAccounts: disabledAccounts)
        prefs.setEnabled(on)
        apply(prefs)
    }

    func setEnabled(_ on: Bool, account: String) {
        var prefs = MailOvernightDraftPreferences(enabled: enabled, disabledAccounts: disabledAccounts)
        prefs.setEnabled(on, account: account)
        apply(prefs)
    }

    func targetAccounts(in source: MailLiveSource) -> [String] {
        let connected = source.accounts.filter { $0.state == .connected }.map(\.id)
        return MailOvernightDraftPreferences(enabled: enabled, disabledAccounts: disabledAccounts)
            .enabledAccounts(from: connected)
    }

    private func apply(_ prefs: MailOvernightDraftPreferences) {
        prefs.save(to: defaults)
        enabled = prefs.enabled
        disabledAccounts = prefs.disabledAccounts
        batch?.cancel()
        if started { schedule() } else { start() }
    }

    func start() {
        guard !started else { return }
        started = true
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.schedule() } }
        schedule()
    }

    private func schedule() {
        timer?.cancel()
        guard enabled else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled, let self {
                let now = clock()
                let next: Date
                if let night = MailDraftNight.current(at: now) {
                    if self.batch == nil {
                        let job = Task(priority: .utility) { await self.run(night: night) }
                        self.batch = job
                        await job.value
                        self.batch = nil
                    }
                    next = min(night.end, clock().addingTimeInterval(15 * 60))
                } else {
                    next = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 22, minute: 0),
                        matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
                }
                do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) }
                catch { return }
            }
        }
    }

    private func run(night: MailDraftNight) async {
        guard #available(macOS 26.0, *), enabled, ModuleStore.shared.includes(.email),
              let session = await MailApplication.shared.readySession(), let source = session.source.liveMailSource else { return }
        let changes = ModuleStore.shared.objectWillChange
            .merge(with: session.navigation.$composer.dropFirst().map { _ in () }).eraseToAnyPublisher()
        await runPass(night: night, source: source, isEditing: { session.composer?.host == $0 },
            invalidations: changes, moduleEnabled: { ModuleStore.shared.includes(.email) }, makeProvider: MailDraftAssistant.provider,
            onVoiceFeedback: { event in
                Task.detached(priority: .utility) {
                    try? MailVoiceFeedbackStore(baseDirectory: MailVoiceFeedbackStore.defaultDirectory).append(event)
                }
            })
        let active = targetAccounts(in: source)
        guard !Task.isCancelled, enabled, !active.isEmpty, clock() < night.end, ModuleStore.shared.includes(.email) else { return }
        await MailVoiceAdapterManager.shared.runOvernightMaintenanceIfNeeded(source: source, accounts: active, now: clock())
    }

    static func defaultCalendarAuthorized(account: String) -> Bool {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let service = GoogleCalendarService.shared
        return service.accounts.contains(where: { $0.id.lowercased() == normalized })
            && !service.accountsNeedingReconnect.contains(normalized)
    }

    @available(macOS 26.0, *)
    func runPass(night: MailDraftNight, source: MailLiveSource, isEditing: (MailConversationID) -> Bool,
                 invalidations: AnyPublisher<Void, Never>, moduleEnabled: () -> Bool, makeProvider: () -> (([String: Any]) async throws -> String),
                 makeWriter: (() -> MailAIModel)? = nil,
                 calendarAuthorized: (String) -> Bool = MailOvernightDraftScheduler.defaultCalendarAuthorized,
                 onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)? = nil) async {
        let suite = suiteName
        let clock = self.clock
        for account in targetAccounts(in: source) {
            let cursors = defaults.dictionary(forKey: progressKey) as? [String: Data] ?? [:]
            var scan = MailOvernightScan.resume(cursors[account], night: night)
            if let next = scan.notBefore, clock() < next { continue }
            func persist() {
                guard let data = try? JSONEncoder().encode(scan) else { return }
                var all = defaults.dictionary(forKey: progressKey) as? [String: Data] ?? [:]
                all[account] = data
                defaults.set(all, forKey: progressKey)
            }
            func enabled() -> Bool {
                !Task.isCancelled && isEnabled(for: account) && clock() < night.end && moduleEnabled()
            }
            guard enabled() else { continue }
            do {
                let page = try await source.overnightCandidates(since: night.start.addingTimeInterval(-86400), limit: 12, accounts: [account], before: scan.before)
                for conversation in page.conversations {
                    guard enabled() else { return }
                    if isEditing(conversation.id) { continue }
                    guard let latest = conversation.messages.last, !scan.processed.contains(latest.id),
                          let identity = source.accounts.first(where: { $0.id == account && $0.state == .connected })?.identities.first(where: \.isDefault) else { continue }
                    let addresses = Set(source.accounts.flatMap { $0.identities.map { $0.address.lowercased() } } + [account])
                    let body = await source.body(latest.id)
                    guard body != .notOnDevice else { continue }
                    func reviewed() { scan.processed.insert(latest.id); persist() }
                    let provider = makeProvider()
                    let isCalendarAuthorized = calendarAuthorized(account)
                    let decision = try await MailAutomaticReplyEligibility.decide(conversation, ownerAddresses: addresses,
                        body: body, for: latest.id, calendarAuthorized: isCalendarAuthorized, generate: { request in
                            guard enabled(), !isEditing(conversation.id) else { throw CancellationError() }
                            try source.checkComposerEvidenceAccess(for: conversation.id)
                            let result = try await provider(request)
                            try source.checkComposerEvidenceAccess(for: conversation.id)
                            return result
                        })
                    guard case .candidate(let anchor) = decision,
                          anchor == latest.id else { reviewed(); continue }
                    let recipients = MailReplyRules.recipients(for: .reply(to: anchor), original: latest, myAddresses: addresses)
                    guard !recipients.to.isEmpty else { reviewed(); continue }
                    let context = Self.context(conversation, latest: latest, identity: identity, recipients: recipients, body: body)
                    let quotedText = context.quote.flatMap(\.text).map { MailPlainText.string($0) } ?? ""
                    let voiceProfile: MailVoiceProfile?
                    do {
                        voiceProfile = try await source.voiceProfile(
                            for: conversation.id,
                            recipients: recipients.to.map(\.address) + recipients.cc.map(\.address)
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        voiceProfile = nil
                    }
                    let run: MailAIRun
                    do {
                        let writer = makeWriter?() ?? MailAIModel.current()
                        run = try await MailVoiceCandidateSelector.choose(
                            maxCandidates: MailVoiceCandidateSelector.defaultMaxCandidates,
                            inboundText: quotedText,
                            profile: voiceProfile,
                            shouldContinue: { enabled() && !isEditing(conversation.id) },
                            draftText: { candidate in
                                if case .draft(let text) = candidate.outcome { return text }
                                return nil
                            },
                            onRejected: { rejectedDraft, _ in
                                let nowMillis = Int64(clock().timeIntervalSince1970 * 1_000)
                                let register = voiceProfile?.register.rawValue ?? MailVoiceRegister.external.rawValue
                                let inboundPrompt = MailVoiceFeedbackClassifier.boundedInboundPrompt(instruction: nil, quotedEmail: quotedText)
                                if let event = MailVoiceFeedbackClassifier.gateRejectedEvent(
                                    account: account,
                                    register: register,
                                    inboundPrompt: inboundPrompt,
                                    generatedDraft: rejectedDraft,
                                    nowMillis: nowMillis
                                ) {
                                    onVoiceFeedback?(event)
                                }
                            },
                            generate: { _, retryHint in
                                try await MailDraftAssistant.replyRun(
                                    instruction: "Draft a reply to the selected message.",
                                    context: context,
                                    body: "",
                                    source: source,
                                    thinking: .low,
                                    model: writer,
                                    voiceContext: .resolved(voiceProfile),
                                    voiceRetryHint: retryHint
                                )
                            }
                        )
                    } catch is MailDraftAssistant.NeedsInput { reviewed(); continue }
                    catch is MailDraftPrompt.UnverifiedLink { reviewed(); continue }
                    guard enabled(), !isEditing(conversation.id) else { continue }
                    guard let current = try await source.overnightConversation(conversation.id),
                          let last = current.messages.last,
                          last == latest, current.subject == conversation.subject else { continue }
                    let freshBody = await source.body(anchor)
                    guard enabled(), !isEditing(conversation.id), freshBody == body, MailAutomaticReplyEligibility.canRevalidate(current, ownerAddresses: addresses, body: freshBody, for: anchor) else { continue }
                    let permit = OSAllocatedUnfairLock(initialState: true)
                    let observation = invalidations.sink { permit.withLock { $0 = false } }
                    defer { observation.cancel() }
                    let isEnabled: @Sendable () -> Bool = {
                        let settings = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
                        return permit.withLock { $0 } && !Task.isCancelled && clock() < night.end &&
                            MailOvernightDraftPreferences.read(from: settings).isEnabled(for: account)
                    }
                    let stored = MailAIStoredOutcome(run, anchor: anchor.message).data
                    let saved: Bool
                    if case .draft(let text) = run.outcome {
                        saved = try await source.saveOvernightDraft(body: text, for: conversation.id, anchor: anchor, isEnabled: isEnabled)
                        if saved, let stored { try? await source.recordOvernightOutcome(stored, for: conversation.id, anchor: anchor) }
                    } else if let stored {
                        saved = try await source.saveOvernightOutcome(stored, for: conversation.id, anchor: anchor, isEnabled: isEnabled)
                    } else { saved = false }
                    if saved { reviewed() }
                }
                if enabled() {
                    scan.before = page.next
                    scan.notBefore = clock().addingTimeInterval(15 * 60)
                    persist()
                }
            } catch is CancellationError { return }
            catch { continue }
        }
    }

    private static func context(_ conversation: MailConversation, latest: MailMessage, identity: MailIdentity,
                                recipients: MailReplyRules.Recipients, body: MailBody) -> MailComposerModel.AssistantDraftContext {
        typealias Envelope = MailDraftPrompt.Envelope
        func party(_ p: MailPerson) -> Envelope.Party { .init(name: p.name, address: p.address) }
        let anchor = latest.id
        let header = Envelope.SelectedMessage(account: anchor.account, threadID: conversation.id.thread,
            messageID: anchor.message, direction: .incoming, from: party(latest.from), to: latest.to.map(party), cc: latest.cc.map(party))
        let envelope = Envelope(mode: .reply, from: .init(name: identity.name, address: identity.address),
            to: recipients.to.map(party), cc: recipients.cc.map(party), selectedMessage: header)
        return .init(draftID: nil, conversation: conversation.id, sender: identity,
            subject: MailReplyRules.subject(for: .reply(to: anchor), original: conversation.subject),
            quote: MailReplyRules.quote(message: latest, body: body, subject: conversation.subject, forward: false),
            recipients: [recipients.to, recipients.cc, []], typedRecipients: [], replyStyle: .reply,
            selectedMessageID: anchor, envelope: envelope, outgoingAttachmentCount: 0)
    }
}
#endif
