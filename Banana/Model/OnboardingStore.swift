import SwiftUI
import Combine
import EventKit
import CoreLocation
import UserNotifications

@MainActor
final class OnboardingStore: NSObject, ObservableObject {
    @Published var completed: Bool
    @Published var notifStatus: UNAuthorizationStatus = .notDetermined
    @Published var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var remindersStatus: EKAuthorizationStatus
    @Published private(set) var calendarErrorMessage: String?
    @Published private(set) var tick = 0
    @Published private(set) var notificationsKnown = false
    @Published private(set) var remindersAskedAndNotAllowed = UserDefaults.standard.bool(forKey: "remindersAskedNotAllowed")
    private let remindersAskedKey = "remindersAskedNotAllowed"

    @Published var step: OnboardingStep = OnboardingStore.savedStep ?? .welcome {
        didSet { if step != oldValue { UserDefaults.standard.set(step.rawValue, forKey: Self.stepKey) } }
    }
    static var savedStep: OnboardingStep? {
        UserDefaults.standard.string(forKey: stepKey).flatMap(OnboardingStep.init(rawValue:))
    }
    private static let stepKey = "onboardingStep"

    enum CopiesState: Equatable {
        case idle
        case loading
        case ready(BusyCopyPreview, updated: Bool)
        case applying(BusyCopyPreview)
        case failed(String)
    }
    @Published private(set) var copies: CopiesState = .idle

    @Published private(set) var connectProblem: String?
    @Published private(set) var settlingEmail = false
    @Published private(set) var emailOutcome: EmailSetup.Outcome?

    static var emailInBuild: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--onboarding-stable") { return false }
        #endif
        return AppModule.email.isAvailable
    }
    @Published private(set) var copiesAnswer: OnboardingReceipt.Copies?
    @Published var anchors = DayAnchors()
    @Published var modules: ModuleChoice = ModuleStore.shared.hasChoice ? ModuleStore.shared.choice : .planOnly

    private let key = "onboardingCompleted"
    private var locationWatch: AnyCancellable?
    private lazy var eventStore = EKEventStore()

    override init() {
        completed = UserDefaults.standard.bool(forKey: key)
        remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
        super.init()
        locationWatch = LocationAccess.shared.$status.sink { [weak self] status in
            guard let self, self.locationStatus != status else { return }
            self.locationStatus = status
        }
    }

    func finish() {
        completed = true
        UserDefaults.standard.set(true, forKey: key)
        UserDefaults.standard.removeObject(forKey: Self.stepKey)
    }

    func connectCalendarAndEmail() async -> ConnectAttempt {
        connectProblem = nil
        let google = GoogleCalendarService.shared
        await google.restoreIfNeeded()
        let granted = await google.connect()
        tick += 1
        guard granted != nil, calendarGranted else {
            let attempt: ConnectAttempt = google.lastError.map { .failed($0) } ?? .cancelled
            connectProblem = attempt.problem
            return attempt
        }
        CalendarWriteBack.shared.refreshCalendars()
        Log.sync.notice("google calendar connect finished connected=true")
        await settleEmail()
        return .connected
    }

    func settleEmail(waiting timeout: Duration = .seconds(6)) async {
        settlingEmail = true
        defer { settlingEmail = false }
        let gmailGranted = Self.gmailGrantedAccounts.isEmpty == false
        var eligible: Bool? = Self.sampleEligibility
        if eligible == nil, Self.emailInBuild, gmailGranted {
            let access = FeatureAccessStore.shared
            let deadline = ContinuousClock.now + timeout
            while !access.policyLoaded, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            eligible = access.policyLoaded ? access.emailAvailable : nil
        }
        let outcome = EmailSetup.outcome(inBuild: Self.emailInBuild,
                                         gmailGranted: gmailGranted, eligible: eligible)
        emailOutcome = outcome
        if Self.emailInBuild {
            let on = outcome == .on
            if modules.includes(.email) != on || ModuleStore.shared.choice.includes(.email) != on {
                modules = modules.setting(.email, on: on)
                ModuleStore.shared.set(modules)
            }
        }
    }

    private static var gmailGrantedAccounts: [String] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--onboarding-sample") {
            return ProcessInfo.processInfo.arguments.contains("--onboarding-gmail-unticked") ? [] : ["noor@plan.example"]
        }
        #endif
        guard !EmailSetup.gmailScope.isEmpty else { return [] }
        return GoogleCalendarService.shared.accounts
            .filter { $0.grantedScopes.contains(EmailSetup.gmailScope) }.map(\.email)
    }

    private static var sampleEligibility: Bool? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--onboarding-sample") { return arguments.contains("--onboarding-email-eligible") }
        #endif
        return nil
    }

    func loadCopyPreview() async {
        if case .applying = copies { return }
        copies = .loading
        switch await CalendarWriteBack.shared.previewCopies() {
        case .success(let preview): copies = .ready(preview, updated: false)
        case .failure(let failure): copies = .failed(failure.message)
        }
    }

    func turnOnCopies() async -> Bool {
        guard case .ready(let shown, _) = copies else { return false }
        copies = .applying(shown)
        switch await CalendarWriteBack.shared.turnOnCopies(shown: shown) {
        case .enabled:
            copiesAnswer = .on(count: shown.creates, to: shown.changing.map(\.title))
            copies = .ready(shown, updated: false)
            return true
        case .changed(let fresh):
            copies = .ready(fresh, updated: true)
            return false
        case .failed(let message):
            copies = .failed(message)
            return false
        }
    }

    func keepViewingOnly() {
        CalendarWriteBack.shared.keepViewingOnly()
        copiesAnswer = .off
    }

    func applyAnchors() {
        let anchors = anchors.clamped
        let store = RoutineStore.shared
        for routine in store.routines {
            let kind: DayAnchors.Kind = routine.cueType == .wake ? .wake : routine.cueType == .windDown ? .windDown : .other
            guard let time = anchors.time(for: kind),
                  routine.hour != time.hour || routine.minute != time.minute else { continue }
            var moved = routine
            moved.hour = time.hour
            moved.minute = time.minute
            store.upsert(moved)
        }
        if SmartScheduleStore.shared.settings.defaultWakeMinutes != anchors.wakeMinutes {
            SmartScheduleStore.shared.settings.defaultWakeMinutes = anchors.wakeMinutes
        }
    }

    func completeForReturningUser() {
        guard !completed else { return }
        finish()
    }

    func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if notifStatus != settings.authorizationStatus { notifStatus = settings.authorizationStatus }
        if !notificationsKnown { notificationsKnown = true }
        LocationAccess.shared.recheck()
        await GoogleCalendarService.shared.restoreIfNeeded()
        refreshEventKitAuthorization()
        let allowed = notificationsGranted
        HubStatusStore.shared.update { $0.notificationsAllowed = allowed }
    }

    func refreshEventKitAuthorization() {
        let newRemindersStatus = EKEventStore.authorizationStatus(for: .reminder)
        if remindersStatus != newRemindersStatus { remindersStatus = newRemindersStatus }
        tick += 1
    }

    @discardableResult
    func requestCalendar() async -> Bool {
        calendarErrorMessage = nil
        let google = GoogleCalendarService.shared
        await google.restoreIfNeeded()
        if !google.isConnected { await google.connect() }
        tick += 1
        let connected = calendarGranted
        if connected {
            CalendarWriteBack.shared.refreshCalendars()
        } else {
            calendarErrorMessage = google.lastError
        }
        Log.sync.notice("google calendar connect finished connected=\(connected, privacy: .public)")
        return connected
    }

    @discardableResult
    func requestReminders() async -> Bool {
        let granted = (try? await eventStore.requestFullAccessToReminders()) ?? false
        remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
        let allowed = granted || remindersGranted
        if remindersAskedAndNotAllowed == allowed {
            remindersAskedAndNotAllowed = !allowed
            UserDefaults.standard.set(!allowed, forKey: remindersAskedKey)
        }
        tick += 1
        return allowed
    }

    func remindersState(authorized: Bool) -> SetupState {
        let recorded: RemindersAccess.Recorded = authorized || remindersGranted ? .allowed
            : [.denied, .restricted].contains(remindersStatus) ? .refused : .notDetermined
        return RemindersAccess.state(recorded: recorded, askedAndNotAllowed: remindersAskedAndNotAllowed)
    }

    @discardableResult
    func requestNotifications() async -> Bool {
        let granted = await NotificationService.requestAuthorization()
        await refresh()
        return granted || notificationsGranted
    }
    func requestLocation() {
        LocationAccess.shared.ask()
    }

    var calendarGranted: Bool {
        GoogleCalendarService.shared.isConnected
    }
    var remindersGranted: Bool { remindersStatus == .fullAccess }
    var locationDenied: Bool { locationStatus == .denied || locationStatus == .restricted }
    var locationGranted: Bool {
        #if os(iOS)
        return locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways
        #else
        return locationStatus == .authorizedAlways || locationStatus == .authorized
        #endif
    }
    var notificationsGranted: Bool { notifStatus == .authorized || notifStatus == .provisional }
    var notificationsDenied: Bool { notifStatus == .denied }
    var notificationsNeverAsked: Bool { notificationsKnown && notifStatus == .notDetermined }
}
