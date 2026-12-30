import Combine
import Security
import Foundation
import os

@MainActor
final class BananaAccount: ObservableObject {
    static let shared = BananaAccount()

    @Published private(set) var account: BananaService.Account? {
        didSet {
            if let account {
                #if BANANA_AI
                if account.id != oldValue?.id { AssistantStore.shared.bindHistory(to: account.id) }
                #endif
                FeatureAccessStore.shared.receive(account: account.id, policy: account.featureAccess,
                                                  mailAccounts: account.google.map { $0.email.lowercased() })
            }
            GoogleCalendarService.shared.followLinkedAccounts(LinkedGoogleAccounts.credentials(
                from: account, calendarThroughService: FeatureAccessStore.shared.allows("calendarCloud")))
            let need = BananaService.accountsToSignInAgain(connected: GoogleCalendarService.shared.accounts.map(\.id), account: account)
            if need != GoogleCalendarService.shared.accountsNeedingServiceSignIn {
                PlaybackDiagnostics.shared.log("☁️ account", need.isEmpty
                    ? "the service has Google access for every connected account"
                    : "the service has no Google access for \(need.count) account(s): sign in again")
            }
            GoogleCalendarService.shared.serviceNeedsSignIn(for: need)
        }
    }
    @Published private(set) var working = false
    @Published private(set) var lastError: String?
    @Published private(set) var pushRegistered = false

    var isSignedIn: Bool { session != nil }

    var updatesAreInstant: Bool { BananaService.updatesAreInstant(pushRegistered: pushRegistered, account: account) }

    private static let log = Logger(subsystem: "com.boris.banana", category: "account")
    private static let refusedSessionKeyDefaults = "bananaAccountRefusedSessionKey"
    private static let deviceSecretAccount = "banana-device-secret"
    static let retryDelays: [TimeInterval] = [60, 5 * 60]
    static let keepEvery: TimeInterval = 6 * 3_600

    private let defaults = UserDefaults.standard
    private var session: String?
    private var sessionNeedsKeychainRepair = false
    private var lastSessionVerifiedAt: Date?
    private var pushToken: String?
    private var started = false
    private var watching: AnyCancellable?
    private var capabilityWatch: AnyCancellable?
    private var pass: Task<Void, Never>?
    private var passAgain: String?
    private var retry: Task<Void, Never>?
    private var keeping: Task<Void, Never>?
    private var policyRefresh: Task<Void, Never>?
    private var watchSyncTask: Task<Void, Never>?
    private var transportFailed = false

    private var sessionAccount: String {
        BananaService.sessionKeychainAccount(for: BananaService.host)
    }

    private var refusedSessionKey: String? {
        get { defaults.string(forKey: Self.refusedSessionKeyDefaults) }
        set {
            if let newValue { defaults.set(newValue, forKey: Self.refusedSessionKeyDefaults) }
            else { defaults.removeObject(forKey: Self.refusedSessionKeyDefaults) }
        }
    }

    private func loadStoredSession() -> BananaService.StoredSessionResolution? {
        let service = AppVariant.current.googleKeychainService
        let scoped = sessionAccount
        let host = BananaService.host
        let refused = refusedSessionKey
        let scopedSynced = SyncedKeychain.readSynced(service: service, account: scoped) { String(data: $0, encoding: .utf8) }
        let scopedLocal = SyncedKeychain.readLocal(service: service, account: scoped) { String(data: $0, encoding: .utf8) }
        if let resolved = BananaService.resolveStoredSession(
            host: host,
            scopedSynced: scopedSynced,
            scopedLocal: scopedLocal,
            legacySynced: nil,
            legacyLocal: nil,
            refusedKey: refused
        ) {
            return resolved
        }
        guard scoped != BananaService.legacySessionKeychainAccount else { return nil }
        let legacySynced = SyncedKeychain.readSynced(service: service, account: BananaService.legacySessionKeychainAccount) {
            String(data: $0, encoding: .utf8)
        }
        let legacyLocal = SyncedKeychain.readLocal(service: service, account: BananaService.legacySessionKeychainAccount) {
            String(data: $0, encoding: .utf8)
        }
        return BananaService.resolveStoredSession(
            host: host,
            scopedSynced: scopedSynced,
            scopedLocal: scopedLocal,
            legacySynced: legacySynced,
            legacyLocal: legacyLocal,
            refusedKey: refused
        )
    }

    private init() {
        FeatureAccessStore.shared.reportTransition = { PlaybackDiagnostics.shared.log("feature access", $0) }
        if let resolved = loadStoredSession() {
            session = resolved.session
            sessionNeedsKeychainRepair = resolved.needsKeychainRepair
        }
        FeatureAccessStore.shared.bind(session: session, host: BananaService.host)
    }

    func start() {
        guard BananaService.isAvailable else { return }
        if session == nil, let resolved = loadStoredSession() {
            session = resolved.session
            sessionNeedsKeychainRepair = resolved.needsKeychainRepair
            if refusedSessionKey != nil { refusedSessionKey = nil }
        }
        FeatureAccessStore.shared.bind(session: session, host: BananaService.host)
        if !started {
            started = true
            let google = GoogleCalendarService.shared
            watching = BananaService.calendarWatchChanges(
                calendars: google.$calendars, accounts: google.$accounts,
                unreadable: google.$accountsWithUnreadableCalendars,
                excluded: SmartScheduleStore.shared.$settings.map(\.excludedCalendarIDs))
                .debounce(for: .seconds(3), scheduler: RunLoop.main)
                .sink { [weak self] in self?.runPass(reason: "calendars changed") }
            capabilityWatch = ModuleStore.shared.$choice.map { _ in () }
                .merge(with: FeatureAccessStore.shared.$emailOffered.map { _ in () })
                .merge(with: NotificationCenter.default.publisher(for: AppSettings.mailNotificationsDidChange).map { _ in () })
                .map { _ in
                    BananaService.deviceCapabilities(
                        modules: ModuleStore.shared.effectiveChoice,
                        mailAlerts: AppSettings.currentMailNotificationsEnabled
                    )
                }
                .removeDuplicates().dropFirst()
                .sink { [weak self] _ in Task { await self?.registerDevice() } }
            policyRefresh = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(10 * 60)) } catch { return }
                    guard let self else { return }
                    await self.refresh()
                }
            }
            keeping = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.keepEvery))
                    guard !Task.isCancelled else { return }
                    self?.runPass(reason: "keep")
                }
            }
        }
        runPass(reason: "start")
    }

    private func runPass(reason: String, attempt: Int = 0) {
        retry?.cancel()
        guard pass == nil else { passAgain = reason; return }
        pass = Task { [weak self] in
            guard let self else { return }
            defer {
                self.pass = nil
                if let again = self.passAgain { self.passAgain = nil; self.runPass(reason: again) }
            }
            self.transportFailed = false
            if self.isSignedIn { await self.refreshShared() }
            await self.signInByIdentity()
            if self.isSignedIn {
                await BananaService.finishSignedInPass(
                    registerDevice: { await self.registerDevice() },
                    sendWatchLists: { await self.sendWatchLists() },
                    refreshBookings: { await BookingCenter.shared.refreshIfUnknown() }
                )
            }
            guard self.transportFailed, attempt < Self.retryDelays.count else { return }
            let delay = Self.retryDelays[attempt]
            PlaybackDiagnostics.shared.log("☁️ account", "\(reason): service unreachable, trying again in \(Int(delay)) s")
            self.retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.runPass(reason: "retry", attempt: attempt + 1)
            }
        }
    }

    private func signInByIdentity() async {
        if !isSignedIn && staysSignedOut { return }
        let google = GoogleCalendarService.shared
        let linked = Set((account?.google ?? []).map { $0.email.lowercased() })
        let mintable = google.accounts.filter(\.hasLocalRefreshToken).map(\.id)
        let missing = BananaService.accountsToLink(connected: mintable, linked: linked, signedIn: isSignedIn)
        var disconnected = false
        for email in missing {
            let idToken: String
            do { idToken = try await google.identityToken(forEmail: email) }
            catch {
                Self.log.error("no Google identity token for an account: \(error.localizedDescription, privacy: .public)")
                PlaybackDiagnostics.shared.log("☁️ account", "no identity token for a Google account: \(error.localizedDescription)")
                continue
            }
            guard case var (data, status)? = await send(.identity(idToken: idToken, device: device())) else { continue }
            if status == 409, BananaService.failure(in: data) == "device_taken" {
                newDeviceIdentity()
                guard case let (retried, again)? = await send(.identity(idToken: idToken, device: device())) else { continue }
                (data, status) = (retried, again)
            }
            if status == 200, let answer = try? JSONDecoder().decode(BananaService.SignInAnswer.self, from: data) {
                if let new = answer.session { keep(session: new) }
                else if let current = session { ensureSessionPersisted(current, forceCheck: true) }
                account = answer.account
                lastError = nil
                PlaybackDiagnostics.shared.log("☁️ account", "joined: \(answer.account.google.count) Google account(s), \(answer.account.devices) device(s)")
            } else if status == 403, BananaService.failure(in: data) == "disconnected" {
                disconnected = true
            } else if status == 409 {
                lastError = "A Google account here belongs to another Banana account."
            } else {
                Self.log.error("identity sign-in for an account answered \(status, privacy: .public)")
            }
        }
        if disconnected && !isSignedIn { lastError = Self.disconnectedMessage }
    }

    static let disconnectedMessage = "That Google account was disconnected from Banana. Sign in with one still connected."

    #if DEBUG
    func showRefusalForPreview() { lastError = Self.disconnectedMessage }
    #endif

    func googleSignedIn(code: String?) async {
        guard BananaService.isAvailable else { return }
        guard let code else {
            PlaybackDiagnostics.shared.log("☁️ account", "Google gave no code for the service at a sign-in")
            return
        }
        await BananaService.completeGoogleSignIn(
            setWorking: { self.working = $0 },
            signIn: {
                guard case let (data, status)? = await self.send(.signIn(code: code, device: self.device())) else { return false }
                switch status {
                case 200:
                    self.staysSignedOut = false
                    guard let answer = try? JSONDecoder().decode(BananaService.SignInAnswer.self, from: data) else { return false }
                    if let new = answer.session { self.keep(session: new) }
                    else if let current = self.session { self.ensureSessionPersisted(current, forceCheck: true) }
                    self.account = answer.account
                    self.lastError = nil
                    if answer.account.google.contains(where: { $0.access == false }) {
                        PlaybackDiagnostics.shared.log("☁️ account", "signed in with a code, but the service still lacks Google access for an account")
                    }
                    return true
                case 409 where BananaService.failure(in: data) == "device_taken":
                    self.newDeviceIdentity()
                    self.runPass(reason: "new device id")
                case 409:
                    self.lastError = "That Google account belongs to another Banana account."
                case 403 where BananaService.failure(in: data) == "disconnected":
                    self.lastError = Self.disconnectedMessage
                default:
                    PlaybackDiagnostics.shared.log("☁️ account", "sign-in with a code answered \(status)")
                }
                return false
            },
            startWatchSync: {
                self.watchSyncTask = Task { [weak self] in
                    await self?.sendWatchLists()
                }
            }
        )
    }

    func googleDisconnected(email: String) async {
        #if !BANANA_PUBLIC
        scheduleVoicePurge(account: email)
        #endif
        guard isSignedIn else { return }
        if case let (data, 200)? = await send(.channels),
           let channels = try? JSONDecoder().decode(BananaService.ChannelsAnswer.self, from: data).channels {
            let matching = channels.filter { $0.email.lowercased() == email.lowercased() }
            await close(matching)
        }
        _ = await send(.unlink(email: email))
        await refresh()
    }

    private var sharedRefresh: (id: UUID, task: Task<Bool, Never>)?
    private var sharedRefreshFailedAt: Date?

    @discardableResult
    func refreshShared() async -> Bool {
        if let running = sharedRefresh { return await running.task.value }
        if let failed = sharedRefreshFailedAt, Date().timeIntervalSince(failed) < 60 { return false }
        let id = UUID()
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            defer {
                if self.sharedRefresh?.id == id { self.sharedRefresh = nil }
            }
            let answered = await self.refresh()
            if self.isSignedIn { self.sharedRefreshFailedAt = answered ? nil : Date() }
            return answered
        }
        sharedRefresh = (id, task)
        return await task.value
    }

    @discardableResult
    func refresh() async -> Bool {
        guard isSignedIn, let requestedSession = session,
              case let (data, status)? = await send(.account), session == requestedSession else { return false }
        guard status == 200, let described = try? JSONDecoder().decode(BananaService.Account.self, from: data) else { return false }
        account = described
        #if !BANANA_PUBLIC
        let okEmails = described.google.filter { $0.status == "ok" }.map(\.email)
        cancelVoicePurge(accounts: okEmails)
        for disconnectedGoogle in described.google where disconnectedGoogle.status == "disconnected" {
            scheduleVoicePurge(account: disconnectedGoogle.email)
        }
        #endif
        ensureSessionPersisted(requestedSession)
        return true
    }

    func deleteAccount() async -> Bool {
        guard BananaService.isAvailable else { return true }
        let hint = account?.google.first?.email ?? GoogleCalendarService.shared.accounts.first?.email
        let code: String
        do { code = try await GoogleCalendarService.shared.freshSignInCode(hint: hint) }
        catch is CancellationError { return false }
        catch {
            lastError = "Google didn\u{2019}t confirm it\u{2019}s you. Try again."
            return false
        }
        working = true
        defer { working = false }
        guard case let (data, status)? = await send(.deleteAccount(code: code)) else {
            lastError = "Couldn\u{2019}t reach the Banana service. Try again."
            return false
        }
        switch status {
        case 204:
            let deleted = account?.id
            staysSignedOut = true
            signedOut()
            #if !BANANA_PUBLIC
            purgeVoiceDataImmediately()
            #endif
            if let deleted { SpaceSyncLaunch.forget(account: deleted) }
            lastError = nil
            return true
        case 404, 409:
            lastError = "That Google account isn\u{2019}t part of this Banana account."
        case 403 where BananaService.failure(in: data) == "disconnected":
            lastError = "That Google account was disconnected from Banana. Use one still connected."
        case 401 where BananaService.failure(in: data) == "google_refused":
            lastError = "Google didn\u{2019}t confirm it\u{2019}s you. Try again."
        default:
            lastError = "Couldn\u{2019}t delete the account. Try again."
        }
        return false
    }

    func signOut() async {
        guard let ending = session else { return }
        staysSignedOut = true
        retry?.cancel()
        guard let host = BananaService.host else { signedOut(); return }
        let status = await BananaService.signOut(session: ending, host: host, everywhere: true) { signedOut() }
        if status != 204 {
            PlaybackDiagnostics.shared.log("☁️ account", "DELETE /v1/session \(status.map { "answered \($0)" } ?? "failed")")
        }
    }

    func pushTokenArrived(_ token: Data) {
        let hex = BananaService.hex(token)
        guard hex != pushToken else { return }
        pushToken = hex
        pushRegistered = false
        PlaybackDiagnostics.shared.log("☁️ push", "token from Apple (\(pushEnvironment))")
        Task { await registerDevice() }
    }

    private let registrar = BananaService.DeviceRegistrar()
    private func registerDevice() async {
        await registrar.registerIfDue(
            current: { [weak self] in
                guard let self, self.isSignedIn, let session = self.session else { return nil }
                return (session, self.device())
            },
            send: { [weak self] device in
                guard let self, case let (data, status)? = await self.send(.device(device)) else { return .failed }
                return BananaService.registration(status: status, failure: BananaService.failure(in: data))
            },
            renew: { [weak self] in self?.newDeviceIdentity() },
            onRegistered: { [weak self] device in
                guard let self else { return }
                self.pushRegistered = device.push != nil
                PlaybackDiagnostics.shared.log("☁️ account", "device registered, push \(device.push == nil ? "no" : "yes") (\(device.pushEnv))")
            }
        )
    }

    var deviceIdentifier: String { deviceID }

    private var deviceID: String {
        if let id = defaults.string(forKey: "bananaDeviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "bananaDeviceID")
        return id
    }

    private var deviceSecret: String? {
        let service = AppVariant.current.googleKeychainService
        if let stored = DeviceKeychain.read(service: service, account: Self.deviceSecretAccount) { return stored }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let secret = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard DeviceKeychain.write(secret, service: service, account: Self.deviceSecretAccount) else { return nil }
        return secret
    }

    private func newDeviceIdentity() {
        defaults.removeObject(forKey: "bananaDeviceID")
        DeviceKeychain.delete(service: AppVariant.current.googleKeychainService, account: Self.deviceSecretAccount)
        PlaybackDiagnostics.shared.log("☁️ account", "this device's id was taken (409 device_taken): registering again with a new id and secret")
    }

    private var pushEnvironment: String {
        PushEnvironment.current(isDevelopmentInstall: Telemetry.channel == "dev")
    }

    private func device() -> BananaService.Device {
        BananaService.Device(id: deviceID, platform: Telemetry.platform, push: pushToken,
                             pushEnv: pushEnvironment,
                             bundle: Bundle.main.bundleIdentifier ?? "com.boris.banana", providerProtocol: 1,
                             capabilities: BananaService.deviceCapabilities(
                                modules: ModuleStore.shared.effectiveChoice,
                                mailAlerts: AppSettings.currentMailNotificationsEnabled
                             ),
                             secret: deviceSecret)
    }

    private var keepingWatches = false

    private var unwatchable: Set<String> {
        get { Set(defaults.stringArray(forKey: "bananaUnwatchableCalendars") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "bananaUnwatchableCalendars") }
    }

    private func sendWatchLists() async {
        guard isSignedIn, let account, !keepingWatches else { return }
        let google = GoogleCalendarService.shared
        guard !google.calendars.isEmpty, google.accountsWithUnreadableCalendars.isEmpty else {
            PlaybackDiagnostics.shared.log("☁️ account", "watches wait for a full calendar list")
            return
        }
        keepingWatches = true
        defer { keepingWatches = false }
        let linked = Set(account.google.filter { $0.status == "ok" }.map { $0.email.lowercased() })
        let wanted = BananaService.watchLists(
            calendars: google.calendars.filter { !$0.isDeleted }.map { ($0.accountEmail, $0.id, $0.isHidden) },
            excluded: SmartScheduleStore.shared.settings.excludedCalendarIDs.union(unwatchable))
            .filter { linked.contains($0.key) }
        if FeatureAccessStore.shared.calendarReadContext != nil {
            await BananaService.syncServerCalendars(wanted) { email, ids in
                _ = await self.send(.serverCalendars(email: email, ids: ids))
            }
            return
        }
        if await BananaService.anyAccountRequiresCloudCalendar(Array(wanted.keys), check: { email in
            try? await Self.requiresCloudCalendar(email: email)
        }) {
            return
        }
        guard case let (data, status)? = await send(.channels), status == 200,
              let channels = try? JSONDecoder().decode(BananaService.ChannelsAnswer.self, from: data).channels else { return }
        let plan = BananaService.watchPlan(wanted: wanted, channels: channels, now: Date())
        let summary = await BananaService.executeWatchPlan(
            open: plan.open,
            close: plan.close,
            replaced: plan.replaced,
            openChannel: { email, calendarID in
                guard case let (openedData, made)? = await self.send(.openChannel(email: email, calendarID: calendarID)),
                      made == 201,
                      let channel = try? JSONDecoder().decode(BananaService.OpenedChannel.self, from: openedData) else {
                    return nil
                }
                return channel
            },
            openWatch: { calendarID, email, channel in
                do {
                    let watch = try await google.openWatch(calendarID: calendarID, email: email, channelID: channel.id,
                                                           token: channel.token, address: channel.address,
                                                           ttlSeconds: channel.ttlSeconds)
                    return .opened(resourceID: watch.resourceID, expiration: watch.expiration)
                } catch is CalendarWatchUnsupported {
                    return .unsupported
                } catch {
                    return .failed(error.localizedDescription)
                }
            },
            confirmChannel: { id, resourceID, expiration in
                guard case let (_, confirmed)? = await self.send(.confirmChannel(id: id, resourceID: resourceID, expiration: expiration)) else {
                    return false
                }
                return (200..<300).contains(confirmed)
            },
            closeWatch: { channelID, resourceID, email in
                await GoogleCalendarService.shared.closeWatch(channelID: channelID, resourceID: resourceID, email: email)
            },
            deleteChannel: { channelID in
                _ = await self.send(.closeChannel(id: channelID))
            }
        )
        if !summary.newlyUnwatchable.isEmpty {
            unwatchable.formUnion(summary.newlyUnwatchable)
        }
        for description in summary.failedDescriptions {
            Self.log.error("couldn't open a calendar watch: \(description, privacy: .public)")
            PlaybackDiagnostics.shared.log("☁️ account", "a calendar watch didn't open: \(description)")
        }
        let newlyUnwatchable = summary.newlyUnwatchable.count
        if summary.opened + summary.failed + newlyUnwatchable + plan.close.count > 0 || account.google.allSatisfy({ $0.watching == 0 }) {
            PlaybackDiagnostics.shared.log(
                "☁️ account",
                "watches: opened \(summary.opened), closed \(plan.close.count), failed \(summary.failed), unwatchable \(newlyUnwatchable) new; "
                + "wanted \(wanted.values.map(\.count).reduce(0, +)) across \(wanted.count) Google account(s)")
            await refresh()
        }
    }

    private func close(_ channels: [BananaService.Channel]) async {
        await BananaService.closeChannels(
            channels,
            closeWatch: { channelID, resourceID, email in
                await GoogleCalendarService.shared.closeWatch(channelID: channelID, resourceID: resourceID, email: email)
            },
            deleteChannel: { channelID in
                _ = await self.send(.closeChannel(id: channelID))
            }
        )
    }

    private var reportedHeld: BananaService.HeldReport?
    private var reportedAlertSettings: (leads: [Int], zone: String)?

    func reportHeldAlerts(_ ids: [String], quiet: [String]) async {
        guard isSignedIn else { return }
        let report = BananaService.HeldReport(ids: ids, calendars: alertCalendars(), quiet: quiet)
        guard report != reportedHeld else { return }
        guard case let (_, 204)? = await send(.heldAlerts(device: deviceID, report: report)) else { return }
        reportedHeld = report
        PlaybackDiagnostics.shared.log("🔔 alert", "told the service this device holds \(report.ids.count) alert(s), rings for \(report.calendars?.count ?? 0) calendar(s), skips \(report.quiet.count)")
    }

    private static let readAlertCalendarsKey = "bananaReadAlertCalendars"

    private func alertCalendars() -> [String]? {
        let google = GoogleCalendarService.shared
        guard !google.accounts.isEmpty else {
            defaults.removeObject(forKey: Self.readAlertCalendarsKey)
            return nil
        }
        let settings = SmartScheduleStore.shared.settings
        let excluded = settings.excludedCalendarIDs.union(settings.mutedCalendarIDs)
        let read = google.calendarListIsComplete ? BananaService.watchLists(
            calendars: google.calendars.filter { !$0.isDeleted }.map { ($0.accountEmail, $0.id, $0.isHidden) },
            excluded: excluded).values.flatMap { $0 } : nil
        if let read { defaults.set(read, forKey: Self.readAlertCalendarsKey) }
        return BananaService.alertCalendars(read: read, lastRead: defaults.stringArray(forKey: Self.readAlertCalendarsKey),
                                            excluded: excluded)
    }

    func alertSettingsChanged(leads: [Int]) async {
        guard isSignedIn else { return }
        let zone = TimeZone.current.identifier
        let settings = (leads: leads.sorted(by: >), zone: zone)
        if let last = reportedAlertSettings, last.leads == settings.leads, last.zone == settings.zone { return }
        guard case let (_, 204)? = await send(.alertSettings(leads: settings.leads, timeZone: zone)) else { return }
        reportedAlertSettings = settings
    }

    func setHealthConsent(_ granted: Bool, version: String) async -> Bool {
        guard isSignedIn else { return false }
        guard case let (_, status)? = await send(.healthConsent(granted: granted, version: version, device: deviceID)) else {
            return false
        }
        return status == 204 || status == 200
    }

    func bookingCall(_ call: BananaService.Call) async -> (data: Data, status: Int)? {
        guard isSignedIn, let (data, status) = await send(call) else { return nil }
        return (data, status)
    }

    private var providerOperationContext: String? {
        guard let account, let host = BananaService.host else { return nil }
        return CloudProviderOperationJournal.context(account: account.id, host: host)
    }

    private var operationBackoff = ProviderOperationBackoff()
    private var operationHolds = CloudOperationHolds()

    private func operationPause(_ queue: ProviderOperationBackoff.Queue) -> TimeInterval? {
        operationBackoff.remaining(for: queue, at: Date())
    }

    private func noteOperationAnswer(_ answer: (Data, Int), for queue: ProviderOperationBackoff.Queue) {
        let now = Date()
        let hadRefusal = operationBackoff.hasRefusal(for: queue)
        operationBackoff.record(answer.1, response: answer.0, for: queue, at: now, jitter: RetryPause.jitter())
        if answer.1 == 429, !hadRefusal, let wait = operationBackoff.remaining(for: queue, at: now) {
            PlaybackDiagnostics.shared.log("☁️ account", "\(queue.rawValue) changes will retry in \(Int(wait)) s")
        } else if hadRefusal, (200..<300).contains(answer.1) {
            PlaybackDiagnostics.shared.log("☁️ account", "service accepts \(queue.rawValue) changes again")
        }
    }

    #if !BANANA_PUBLIC
    private func scheduleVoicePurge(account: String) {
        #if os(macOS) && BANANA_AI
        MailVoiceAdapterManager.shared.scheduleAccountPurge(account)
        #else
        try? MailVoiceDataRetention.shared.schedulePurge(account: account)
        #endif
    }

    private func scheduleVoicePurgeAll(accounts: [String]) {
        #if os(macOS) && BANANA_AI
        MailVoiceAdapterManager.shared.scheduleAllAccountsPurge(accounts: accounts)
        #else
        try? MailVoiceDataRetention.shared.schedulePurgeAll(accounts: accounts)
        #endif
    }

    private func cancelVoicePurge(accounts: [String]) {
        guard !accounts.isEmpty else { return }
        #if os(macOS) && BANANA_AI
        MailVoiceAdapterManager.shared.cancelPendingPurge(accounts: accounts)
        #else
        try? MailVoiceDataRetention.shared.cancelPendingPurge(accounts: accounts)
        #endif
    }

    private func purgeVoiceDataImmediately() {
        #if os(macOS) && BANANA_AI
        MailVoiceAdapterManager.shared.purgeAllImmediately()
        #else
        try? MailVoiceDataRetention.shared.purgeAllImmediately()
        #endif
    }

    private static let mailJournal = CloudProviderOperationJournal(
        directory: AppSupport.directory.appending(path: "mail-cloud-operations", directoryHint: .isDirectory))

    func mailAttachmentRequest(reference: String, operation: String, hash: String, data: Data) async throws {
        let route = try CloudMailReference(value: reference)
        guard data.count <= 1024 * 1024, UUID(uuidString: operation) != nil,
              hash.count == 64, hash.allSatisfy({ $0.isASCII && "0123456789abcdef".contains($0) }),
              let requestSession = session, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        try Task.checkCancellation()
        guard let answer = await send(.mailAttachment(email: route.email, operation: operation, hash: hash, data: data)) else { throw GmailError.unknownOutcome }
        guard session == requestSession, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        guard answer.1 == 204 else { throw GmailDraftRejection(status: answer.1, body: answer.0) }
    }

    func mailDraftRequest(reference: String, body: Data) async throws -> Data {
        let route = try CloudMailReference(value: reference)
        let request = try JSONDecoder().decode(GmailDraftMutation.self, from: body)
        guard request.email.lowercased() == route.email,
              let requestSession = session, FeatureAccessStore.shared.mailContext == route.context else {
            throw GmailError.networkDisabled
        }
        try Task.checkCancellation()
        guard let answer = await send(.mailDraft(body)) else { throw GmailError.unknownOutcome }
        guard session == requestSession, FeatureAccessStore.shared.mailContext == route.context else {
            throw GmailError.networkDisabled
        }
        guard (200..<300).contains(answer.1) else {
            throw GmailDraftRejection(status: answer.1, body: answer.0)
        }
        return answer.0
    }

    func mailFeedRequest(kind: String, reference: String, body: Data) async throws -> (Data, Int) {
        let route = try CloudMailReference(value: reference)
        guard let requestSession = session, FeatureAccessStore.shared.mailContext == route.context,
              (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["email"] as? String == route.email else {
            throw GmailError.networkDisabled
        }
        try Task.checkCancellation()
        let call: BananaService.Call = kind == "sender-policy" ? .mailSenderPolicy(body)
            : kind == "check" ? .mailCheck(body) : kind == "content" ? .mailContent(body) : .mailFeed(body)
        guard let answer = await send(call) else { throw GmailError.unknownOutcome }
        guard session == requestSession, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        return answer
    }

    func senderImagesRequest(_ call: BananaService.Call) async -> (Data, Int)? {
        guard let host = BananaService.host, let session, FeatureAccessStore.shared.allows("email") else { return nil }
        var request = BananaService.request(call, host: host, session: session)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func mailRequest(path: [String], reference: String, query: [URLQueryItem], method: String, body: Data?) async throws -> GmailHTTP.Reply {
        let route = try CloudMailReference(value: reference)
        guard let requestSession = session, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        let envelope = try CloudMailRequest.body(path: path, email: route.email, query: query, method: method, body: body)
        let ticket: CloudProviderOperationJournal.Ticket?
        if method == "GET" { ticket = nil }
        else {
            guard let operationContext = providerOperationContext else { throw GmailError.networkDisabled }
            ticket = try await Self.mailJournal.prepare(envelope: envelope, context: operationContext)
        }
        try Task.checkCancellation()
        guard session == requestSession, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        let call: BananaService.Call = ticket.map { .mailOperation($0.body) } ?? .mailRead(envelope)
        if ticket != nil, let wait = operationPause(.mail) { throw GmailError.limited(.user, retryAfter: wait) }
        guard let answer = try? await response(call).get() else { throw GmailError.unknownOutcome }
        guard session == requestSession, FeatureAccessStore.shared.mailContext == route.context else { throw GmailError.networkDisabled }
        if ticket != nil { noteOperationAnswer((answer.0, answer.1), for: .mail) }
        if (200..<300).contains(answer.1) {
            if let ticket { try? await Self.mailJournal.acknowledged(ticket) }
            return GmailHTTP.Reply(data: answer.0, overnightRevision: answer.2)
        }
        if let ticket, CloudProviderOperationJournal.isTerminal(status: answer.1, response: answer.0, ticket: ticket) {
            try? await Self.mailJournal.acknowledged(ticket)
        }
        throw GmailHTTPRules.failure(status: answer.1, data: answer.0, retryAfter: nil)
    }
    #endif

    private static let calendarJournal = CloudProviderOperationJournal(
        directory: AppSupport.directory.appending(path: "calendar-cloud-operations", directoryHint: .isDirectory))

    static func requiresCloudCalendar(email: String) async throws -> Bool {
        guard let host = BananaService.host else { return false }
        return try await calendarJournal.requiresCloud(email: email, host: host)
    }

    func calendarOperation(url: URL, method: String, body: Data?, ifMatch: String?,
                           email: String, context: String) async throws -> (Data, Int) {
        try Task.checkCancellation()
        guard let requestSession = session, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        guard let host = BananaService.host else { throw CloudCalendarSnapshot.Failure.unavailable }
        try await Self.calendarJournal.claim(email: email, host: host)
        guard let operationContext = providerOperationContext else { throw CloudCalendarSnapshot.Failure.contextChanged }
        let ticket = try await Self.calendarJournal.prepare(url: url, method: method, body: body,
            ifMatch: ifMatch, email: email, context: operationContext)
        try Task.checkCancellation()
        guard session == requestSession, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        if let pause = operationPause(.calendar) { throw CloudOperationHeld(seconds: pause, reason: "429") }
        if let wait = operationHolds.remaining(ticket.key, at: Date()) {
            throw CloudOperationHeld(seconds: wait, reason: "held")
        }
        let sentAt = Date()
        let answer: (Data, Int)
        switch await exchange(.calendarOperation(ticket.body)) {
        case .success(let received):
            answer = received
        case .failure(let error):
            if let wait = operationHolds.unanswered(ticket.key, after: error, sentAt: sentAt, now: Date()) {
                throw CloudOperationHeld(seconds: wait, reason: "unanswered")
            }
            throw CloudCalendarSnapshot.Failure.unavailable
        }
        guard session == requestSession, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        noteOperationAnswer(answer, for: .calendar)
        let settled = CloudProviderOperationJournal.isTerminal(status: answer.1, response: answer.0, ticket: ticket)
        if settled { try? await Self.calendarJournal.acknowledged(ticket) }
        if let wait = operationHolds.answered(ticket.key, status: answer.1, settled: settled, now: Date()) {
            throw CloudOperationHeld(seconds: wait, reason: "409")
        }
        return answer
    }

    func calendarRead(url: URL, email: String, context: String) async throws -> (Data, Int) {
        try Task.checkCancellation()
        guard let requestSession = session, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        guard let host = BananaService.host else { throw CloudCalendarSnapshot.Failure.unavailable }
        try await Self.calendarJournal.claim(email: email, host: host)
        guard session == requestSession, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        let read = try CloudCalendarRequest(url: url, email: email)
        guard let answer = await send(.calendarRead(read)) else { throw CloudCalendarSnapshot.Failure.unavailable }
        try Task.checkCancellation()
        guard session == requestSession, FeatureAccessStore.shared.calendarReadContext == context else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        if (200..<300).contains(answer.1) {
            try GoogleCalendarService.shared.retireDirectAccessAfterCloudRead(email: email)
        }
        return answer
    }

    func calendarSnapshot(from: Date, to: Date) async throws -> CloudCalendarSnapshot {
        let bounds = try CloudCalendarSnapshot.bounds(from: from, to: to)
        guard let requestSession = session, let accountID = account?.id,
              FeatureAccessStore.shared.allows("calendarCloud") else { throw CloudCalendarSnapshot.Failure.unavailable }
        guard let (data, status) = await send(.calendarSnapshot(from: bounds.from, to: bounds.to)) else {
            throw CloudCalendarSnapshot.Failure.unavailable
        }
        guard session == requestSession, account?.id == accountID,
              FeatureAccessStore.shared.allows("calendarCloud") else { throw CloudCalendarSnapshot.Failure.contextChanged }
        guard status == 200 else { throw CloudCalendarSnapshot.Failure.unavailable }
        let result = try await Task.detached(priority: .userInitiated) {
            try CloudCalendarSnapshot.decode(data, from: bounds.from, to: bounds.to)
        }.value
        guard session == requestSession, account?.id == accountID,
              FeatureAccessStore.shared.allows("calendarCloud") else { throw CloudCalendarSnapshot.Failure.contextChanged }
        return result
    }

    func deliverAlertClear(_ target: AlertClear.Target) async -> AlertClearOutbox.Answer {
        guard isSignedIn else { return .later }
        let call: BananaService.Call
        switch target {
        case .event(let id):
            call = .clearAlert(id: id, device: deviceID)
        case .mail(let account, let thread, let message):
            guard thread != nil || message != nil else { return .refused(400) }
            call = .clearMailAlert(account: account, thread: thread, message: message, device: deviceID)
        }
        return AlertClearOutbox.answer(status: await send(call)?.1)
    }

    private func keep(session new: String) {
        session = new
        staysSignedOut = false
        if refusedSessionKey != nil { refusedSessionKey = nil }
        sessionNeedsKeychainRepair = false
        lastSessionVerifiedAt = Date()
        FeatureAccessStore.shared.bind(session: new, host: BananaService.host)
        SyncedKeychain.writeSyncedAndLocal(Data(new.utf8), service: AppVariant.current.googleKeychainService,
                                           account: sessionAccount)
    }

    private func ensureSessionPersisted(_ verifiedSession: String, forceCheck: Bool = false) {
        guard session == verifiedSession else { return }
        staysSignedOut = false
        if refusedSessionKey != nil { refusedSessionKey = nil }
        let checkInterval: TimeInterval = 10 * 60
        let due = forceCheck || sessionNeedsKeychainRepair
            || (lastSessionVerifiedAt.map { Date().timeIntervalSince($0) >= checkInterval } ?? true)
        guard due else { return }
        lastSessionVerifiedAt = Date()
        let service = AppVariant.current.googleKeychainService
        let scoped = sessionAccount
        let data = Data(verifiedSession.utf8)
        let local = SyncedKeychain.readLocal(service: service, account: scoped) { String(data: $0, encoding: .utf8) }
        let synced = SyncedKeychain.readSynced(service: service, account: scoped) { String(data: $0, encoding: .utf8) }
        var repaired: [String] = []
        if local != verifiedSession, SyncedKeychain.writeLocal(data, service: service, account: scoped) {
            repaired.append("local")
        }
        if (synced ?? "").isEmpty, SyncedKeychain.writeSynced(data, service: service, account: scoped) {
            repaired.append("synced")
        }
        sessionNeedsKeychainRepair = false
        if !repaired.isEmpty {
            PlaybackDiagnostics.shared.log("☁️ account", "repaired session storage (\(repaired.joined(separator: ", ")))")
        }
    }

    private var provingAgain = false
    var isProvingAgain: Bool { provingAgain }

    private var staysSignedOut: Bool {
        get { defaults.bool(forKey: "bananaAccountDeleted") }
        set { defaults.set(newValue, forKey: "bananaAccountDeleted") }
    }

    private func proveAgain(after ended: String) {
        guard !provingAgain else { return }
        if let stored = SyncedKeychain.readSynced(service: AppVariant.current.googleKeychainService, account: sessionAccount,
                                                  { String(data: $0, encoding: .utf8) }),
           !stored.isEmpty,
           stored != ended,
           BananaService.sessionRefusalKey(host: BananaService.host, session: stored) != refusedSessionKey {
            keep(session: stored)
            runPass(reason: "adopted stored session")
            return
        }
        provingAgain = true
        session = nil
        FeatureAccessStore.shared.bind(session: nil, host: BananaService.host)
        PlaybackDiagnostics.shared.log("☁️ account", "session ended: proving it again")
        Task { [weak self] in
            guard let self else { return }
            await self.signInByIdentity()
            self.provingAgain = false
            if self.isSignedIn { self.runPass(reason: "proved again") } else { self.refused(ended) }
        }
    }

    private func refused(_ refused: String) {
        let stored = SyncedKeychain.readSynced(service: AppVariant.current.googleKeychainService,
                                               account: sessionAccount) { String(data: $0, encoding: .utf8) }
        switch BananaService.afterRefusal(refused: refused, stored: stored) {
        case .use(let current)
            where BananaService.sessionRefusalKey(host: BananaService.host, session: current) != refusedSessionKey:
            keep(session: current)
            PlaybackDiagnostics.shared.log("☁️ account", "a refused session was not the stored one: the stored one is used")
            runPass(reason: "adopted stored session")
        default:
            refusedSessionKey = BananaService.sessionRefusalKey(host: BananaService.host, session: refused)
            signedOut(removing: Data(refused.utf8), includeSynced: false)
        }
    }

    private func signedOut(removing refused: Data? = nil, includeSynced: Bool = true) {
        let emails = account?.google.map(\.email) ?? []
        watchSyncTask?.cancel()
        watchSyncTask = nil
        session = nil
        FeatureAccessStore.shared.bind(session: nil, host: BananaService.host)
        account = nil
        pushRegistered = false
        registrar.reset()
        sharedRefreshFailedAt = nil
        sessionNeedsKeychainRepair = false
        lastSessionVerifiedAt = nil
        reportedHeld = nil
        reportedAlertSettings = nil
        SyncedKeychain.forgetSession(service: AppVariant.current.googleKeychainService,
                                     accounts: Array(Set([sessionAccount, BananaService.legacySessionKeychainAccount])),
                                     refused: refused, includeSynced: includeSynced)
        defaults.removeObject(forKey: "bananaWatchLists")
        defaults.removeObject(forKey: Self.readAlertCalendarsKey)
        #if !BANANA_PUBLIC
        scheduleVoicePurgeAll(accounts: emails)
        #endif
        PlaybackDiagnostics.shared.log("☁️ account", includeSynced ? "signed out" : "signed out locally")
    }

    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    func desktopRelaySocket(link: String, hostChallenge: String? = nil) -> URLRequest? {
        guard let session, let host = BananaService.host else { return nil }
        return BananaService.desktopRelayRequest(host: host, session: session, link: link, hostChallenge: hostChallenge)
    }
    #endif

    func linkKey() async -> String? {
        struct Answer: Decodable { var key: String }
        guard isSignedIn, case let (data, 200)? = await send(.linkKey) else { return nil }
        return (try? JSONDecoder().decode(Answer.self, from: data))?.key
    }

    private func send(_ call: BananaService.Call) async -> (Data, Int)? {
        try? await exchange(call).get()
    }

    private func exchange(_ call: BananaService.Call) async -> Result<(Data, Int), Error> {
        await response(call).map { ($0.0, $0.1) }
    }

    private func response(_ call: BananaService.Call, attempt: Int = 0) async -> Result<(Data, Int, String?), Error> {
        guard let host = BananaService.host else { return .failure(CloudCalendarSnapshot.Failure.unavailable) }
        let requestSession = session
        let request = BananaService.request(call, host: host, session: requestSession)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, let requestSession { sessionRefused(requestSession, answer: data) }
            if status >= 400 {
                let named = [BananaService.operationForLog(call), BananaService.failureForLog(in: data)].compactMap { $0 }
                PlaybackDiagnostics.shared.log("☁️ account", "\(request.httpMethod ?? "") \(request.url?.path(percentEncoded: false) ?? "") answered \(status) \(named.joined(separator: " "))")
            }
            let revision = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Banana-Overnight-Revision")
            return .success((data, status, revision))
        } catch {
            if BananaService.repeats(call, after: error, attempt: attempt) {
                PlaybackDiagnostics.shared.log("☁️ account", "\(request.httpMethod ?? "") \(request.url?.path(percentEncoded: false) ?? "") lost its connection, asking again")
                return await response(call, attempt: attempt + 1)
            }
            transportFailed = true
            Self.log.error("service call failed: \(error.localizedDescription, privacy: .public)")
            let named = BananaService.operationForLog(call).map { " \($0)" } ?? ""
            PlaybackDiagnostics.shared.log("☁️ account", "\(request.httpMethod ?? "") \(request.url?.path(percentEncoded: false) ?? "")\(named) failed: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    func sessionRefused(_ requestSession: String, answer data: Data) {
        guard session == requestSession, BananaService.failure(in: data) == "signed_out" else { return }
        if BananaService.reproves(in: data) { proveAgain(after: requestSession) }
        else if BananaService.wasDeleted(in: data) {
            staysSignedOut = true
            signedOut(removing: Data(requestSession.utf8), includeSynced: true)
        } else {
            refused(requestSession)
        }
    }

    var authorization: String? { session }
}
