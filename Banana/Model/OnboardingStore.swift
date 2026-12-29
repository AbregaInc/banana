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

    typealias CalendarLoadState = OnboardingCalendarLoadState
    @Published private(set) var calendarLoad: CalendarLoadState = .loading
    private var calendarLoader = OnboardingCalendarLoadMachine()
    private var loadingCalendars = false

    @Published private(set) var connectProblem: String?
    @Published private(set) var emailOutcome: EmailSetup.Outcome?
    #if DEBUG
    @Published private(set) var sampleConnected = !ProcessInfo.processInfo.arguments.contains("--onboarding-start-disconnected")
    private var sampleCopiesFailedOnce = false
    #endif
    private let pendingEmailKey = "onboardingPendingEmailAccounts"
    private var emailPolicyWatch: AnyCancellable?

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
        let access = FeatureAccessStore.shared
        emailPolicyWatch = access.$policyLoaded.combineLatest(access.$emailAvailable)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.reconcilePendingEmail() }
    }

    func finish() {
        completed = true
        UserDefaults.standard.set(true, forKey: key)
        UserDefaults.standard.removeObject(forKey: Self.stepKey)
    }

    var isReturning: Bool {
        #if DEBUG
        if OnboardingView.isSample { return ProcessInfo.processInfo.arguments.contains("--onboarding-returning") }
        #endif
        return ReturningPerson.isKnown(devicesOnAccount: BananaAccount.shared.account?.devices)
    }

    func connectCalendarAndEmail() async -> ConnectAttempt {
        connectProblem = nil
        #if DEBUG
        if OnboardingView.isSample {
            sampleConnected = true
            settleEmail()
            return .connected
        }
        #endif
        let google = GoogleCalendarService.shared
        await google.restoreIfNeeded()
        let granted = await google.connect(request: EmailSetup.signInRequest(inBuild: Self.emailInBuild))
        tick += 1
        guard granted != nil, calendarGranted else {
            let attempt: ConnectAttempt = google.lastError.map { .failed($0) } ?? .cancelled
            connectProblem = attempt.problem
            return attempt
        }
        CalendarWriteBack.shared.refreshCalendars()
        Log.sync.notice("google calendar connect finished connected=true")
        settleEmail()
        return .connected
    }

    func settleEmail() {
        let accounts = Self.gmailGrantedAccounts
        let outcome = EmailSetup.outcome(inBuild: Self.emailInBuild,
                                         gmailGranted: !accounts.isEmpty, eligible: Self.emailEligibility)
        applyEmail(outcome, accounts: accounts)
    }

    private func reconcilePendingEmail() {
        guard let pending = UserDefaults.standard.stringArray(forKey: pendingEmailKey),
              let eligible = Self.emailEligibility else { return }
        let accounts = Self.gmailGrantedAccounts.filter { pending.contains($0) }
        guard !accounts.isEmpty else { return }
        applyEmail(EmailSetup.outcome(inBuild: Self.emailInBuild, gmailGranted: true, eligible: eligible), accounts: accounts)
    }

    private func applyEmail(_ outcome: EmailSetup.Outcome, accounts: [String]) {
        if emailOutcome != outcome { emailOutcome = outcome }
        if outcome == .off(.eligibilityUnknown) {
            UserDefaults.standard.set(accounts, forKey: pendingEmailKey)
        } else {
            UserDefaults.standard.removeObject(forKey: pendingEmailKey)
        }
    }

    private static var gmailGrantedAccounts: [String] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--onboarding-sample") {
            return ProcessInfo.processInfo.arguments.contains("--onboarding-gmail-unticked") ? [] : ["noor@plan.example"]
        }
        #endif
        let scopes = GoogleScopes.Permission.gmail.scopes
        guard !scopes.isEmpty else { return [] }
        let restored = GoogleCalendarService.shared.accounts
            .filter { Set(scopes).isSubset(of: Set($0.grantedScopes)) }.map(\.email)
        let cloud = FeatureAccessStore.shared.cachedMailAccounts ?? []
        return Array(Set((restored + cloud).map { $0.lowercased() })).sorted()
    }

    private static var emailEligibility: Bool? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--onboarding-sample") { return arguments.contains("--onboarding-email-eligible") }
        #endif
        if let released = FeatureAccessPolicy.productionFeatures { return released.contains("email") }
        let access = FeatureAccessStore.shared
        return access.policyLoaded ? access.emailAvailable : nil
    }

    func loadCalendars(force: Bool = false) async {
        guard !loadingCalendars else { return }
        #if DEBUG
        if OnboardingView.isSample {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--onboarding-calendars-fail"),
               !(force && arguments.contains("--onboarding-calendars-recover-on-retry")) {
                calendarLoader.finish(visibleCount: 0, error: "Calendars couldn\u{2019}t be loaded.")
                calendarLoad = calendarLoader.state
                return
            }
            let visible = OnboardingView.sampleCalendars.filter { !$0.isDeleted && !$0.isHidden }.count
            calendarLoader.finish(visibleCount: visible, error: nil)
            calendarLoad = calendarLoader.state
            return
        }
        #endif
        let google = GoogleCalendarService.shared
        let existingVisible = google.calendars.filter { !$0.isDeleted && !$0.isHidden }.count
        if !force, existingVisible > 0 {
            calendarLoader.finish(visibleCount: existingVisible, error: nil)
            calendarLoad = calendarLoader.state
            return
        }
        loadingCalendars = true
        calendarLoader.startLoading()
        calendarLoad = calendarLoader.state
        defer { loadingCalendars = false }
        await google.refresh()
        let visible = google.calendars.filter { !$0.isDeleted && !$0.isHidden }.count
        if visible > 0 { CalendarWriteBack.shared.refreshCalendars() }
        calendarLoader.finish(visibleCount: visible, error: google.lastError,
                              unreadable: !google.accountsWithUnreadableCalendars.isEmpty)
        calendarLoad = calendarLoader.state
    }

    func loadCopyPreview() async {
        if case .applying = copies { return }
        copies = .loading
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if OnboardingView.isSample, arguments.contains("--onboarding-copies-fail"), !sampleCopiesFailedOnce {
            sampleCopiesFailedOnce = arguments.contains("--onboarding-copies-recover-on-retry")
            copies = .failed("Busy copies couldn\u{2019}t be checked.")
            return
        }
        #endif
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
        #if DEBUG
        if OnboardingView.isSample {
            copiesAnswer = .off
            return
        }
        #endif
        CalendarWriteBack.shared.keepViewingOnly()
        copiesAnswer = .off
    }

    func applyAnchors() {
        let anchors = anchors.clamped
        let store = RoutineStore.shared
        let signedIn = BananaAccount.shared.isSignedIn
        for routine in store.routines {
            let kind: DayAnchors.Kind = routine.cueType == .wake ? .wake : routine.cueType == .windDown ? .windDown : .other
            guard let time = anchors.time(for: kind),
                  routine.hour != time.hour || routine.minute != time.minute else { continue }
            var moved = routine
            moved.hour = time.hour
            moved.minute = time.minute
            if !signedIn { store.answeredBeforeSignIn(moved.id) }
            store.upsert(moved)
        }
        SmartScheduleStore.shared.answerWake(minutes: anchors.wakeMinutes, signedIn: signedIn)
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
        reconcilePendingEmail()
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

    func remindersRecorded(authorized: Bool) -> RemindersAccess.Recorded {
        if authorized || remindersGranted { return .allowed }
        if [.denied, .restricted].contains(remindersStatus) { return .refused }
        return .notDetermined
    }

    func remindersState(authorized: Bool) -> SetupState {
        RemindersAccess.state(recorded: remindersRecorded(authorized: authorized),
                              askedAndNotAllowed: remindersAskedAndNotAllowed)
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
