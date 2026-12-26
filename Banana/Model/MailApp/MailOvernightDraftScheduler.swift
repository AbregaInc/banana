#if os(macOS) && BANANA_AI && !BANANA_PUBLIC
import AppKit
import Foundation
import Combine
import os

extension MacLocalInference.MemoryUnavailable: MailModelResourceFailure {}

@MainActor
final class MailOvernightDraftScheduler: ObservableObject {
    static let shared = MailOvernightDraftScheduler()
    static let lastRunKey = "mailOvernightDraftLastRun"
    static let dismissedRunKey = "mailOvernightDraftDismissedRun"
    private let defaults: UserDefaults
    private let suiteName: String?
    private let clock: @Sendable () -> Date
    @Published private(set) var enabled: Bool
    @Published private(set) var disabledAccounts: Set<String>
    @Published private(set) var lastRunSummary: MailOvernightRunSummary?
    @Published private(set) var isRunSummaryDismissed: Bool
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
        lastRunSummary = defaults.data(forKey: Self.lastRunKey)
            .flatMap { try? JSONDecoder().decode(MailOvernightRunSummary.self, from: $0) }
        isRunSummaryDismissed = defaults.bool(forKey: Self.dismissedRunKey)
    }

    var visibleRunSummary: MailOvernightRunSummary? {
        guard !isRunSummaryDismissed, let summary = lastRunSummary, summary.statusText != nil else { return nil }
        return summary
    }

    func recordRunSummary(_ summary: MailOvernightRunSummary?) {
        guard let pass = summary, pass.hasActivity else { return }
        let summary = pass.accumulating(lastRunSummary)
        let preserveDismissal = isRunSummaryDismissed && pass.preservesDismissal(of: lastRunSummary)
        lastRunSummary = summary
        isRunSummaryDismissed = preserveDismissal
        if let data = try? JSONEncoder().encode(summary) {
            defaults.set(data, forKey: Self.lastRunKey)
        }
        defaults.set(preserveDismissal, forKey: Self.dismissedRunKey)
    }

    func dismissRunSummary() {
        isRunSummaryDismissed = true
        defaults.set(true, forKey: Self.dismissedRunKey)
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
        guard enabled, ModuleStore.shared.includes(.email) else { return }
        let started = ContinuousClock.now
        guard let session = await MailApplication.shared.readySession(), let source = session.source.liveMailSource else {
            PerformanceTelemetry.shared.timed(.overnightPass, since: started, outcome: Task.isCancelled ? "cancelled" : "unavailable")
            return
        }
        let changes = ModuleStore.shared.objectWillChange
            .merge(with: session.navigation.$composer.dropFirst().map { _ in () }).eraseToAnyPublisher()
        let summary = await pass(for: source).run(night: night, source: source, isEditing: { session.composer?.host == $0 },
            invalidations: changes, moduleEnabled: { ModuleStore.shared.includes(.email) },
            makeWriter: { MailAIModel.current(overnight: true) }, calendarAuthorized: Self.defaultCalendarAuthorized,
            reply: { context, writer, voice, retryHint in
                try await MailDraftAssistant.replyRun(instruction: "Draft a reply to the selected message.", context: context, body: "",
                    source: source, thinking: .low, model: writer, voiceContext: .resolved(voice), voiceRetryHint: retryHint)
            },
            onVoiceFeedback: MailVoiceFeedbackStore.writer(for: session.source),
            log: { PlaybackDiagnostics.shared.log("✉️ overnight", $0) })
        let outcome: String
        if Task.isCancelled { outcome = "cancelled" }
        else if summary?.memoryDeferred == true { outcome = "memoryDeferred" }
        else if summary?.hasFailures == true { outcome = "partial" }
        else { outcome = summary == nil ? "noActivity" : "success" }
        PerformanceTelemetry.shared.timed(.overnightPass, since: started, outcome: outcome)
        recordRunSummary(summary)
        guard summary?.memoryDeferred != true else { return }
        let active = targetAccounts(in: source)
        guard !Task.isCancelled, enabled, !active.isEmpty, clock() < night.end, ModuleStore.shared.includes(.email) else { return }
        await MailVoiceAdapterManager.shared.runOvernightMaintenanceIfNeeded(source: source, accounts: active, now: clock())
    }

    func pass(for source: MailLiveSource) -> MailOvernightPass {
        MailOvernightPass(suiteName: suiteName, clock: clock, accounts: targetAccounts(in: source),
                          isEnabled: { [weak self] in self?.isEnabled(for: $0) ?? false },
                          report: { PerformanceTelemetry.shared.feature(.overnightDraft, outcome: $0) })
    }

    static func defaultCalendarAuthorized(account: String) -> Bool {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let service = GoogleCalendarService.shared
        return service.accounts.contains(where: { $0.id.lowercased() == normalized })
            && !service.accountsNeedingReconnect.contains(normalized)
    }
}
#endif
