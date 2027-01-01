import Foundation
import os
import Combine
import GoogleSignIn

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct GoogleCalendarEvent: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let calendarInfoID: String
    let calendarTitle: String
    let calendarColorHex: String?
    let access: GoogleEventEditAccess
    let organizerIsSelf: Bool?
    let etag: String?
    var seriesEtag: String? = nil
    let isRecurring: Bool
    let htmlLink: URL?
    let attendees: [GoogleCalendarAttendee]
    let timeZoneID: String?
    var originalReminders: GoogleCalendarReminderSelection
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String
    var notes: String
    var availability: CalendarEventAvailability
    var reminders: GoogleCalendarReminderSelection
    var recurrenceRules: [String]
    var copyOf: Set<String> = []

    var canEdit: Bool { access == .full }
    var canEditPersonal: Bool { access != .readOnly }
    var otherGuestCount: Int { attendees.filter { !$0.isCurrentUser }.count }
    var notifiesGuests: Bool {
        access == .full && GoogleEventEditPolicy.notifiesGuests(organizerIsSelf: organizerIsSelf,
                                                                 otherGuestCount: otherGuestCount)
    }
    var recurrence: EventRecurrence { EventRepeat.parse(recurrenceRules, start: start) }

    func undoing(_ edited: GoogleCalendarEvent) -> GoogleCalendarEvent {
        var copy = self
        copy.originalReminders = edited.reminders
        return copy
    }

    var patchFields: GoogleEventPatch.Fields {
        GoogleEventPatch.Fields(title: title, start: start, end: end, isAllDay: isAllDay, location: location,
                                notes: notes, availability: availability,
                                reminders: reminders == originalReminders ? nil : reminders,
                                timeZoneID: timeZoneID)
    }

    var currentFields: GoogleEventPatch.Fields {
        GoogleEventPatch.Fields(title: title, start: start, end: end, isAllDay: isAllDay, location: location,
                                notes: notes, availability: availability, reminders: reminders,
                                timeZoneID: timeZoneID)
    }
}

#if DEBUG
extension GoogleCalendarEvent {
    static func preview(invitation: Bool, withGuests: Bool = false, recurring: Bool = true) -> GoogleCalendarEvent {
        let calendar = Calendar.current
        let start = calendar.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 30, weekday: 2),
                                      matchingPolicy: .nextTime) ?? Date()
        let organizer = GoogleCalendarAttendee(email: "sam@example.com", displayName: "Sam Rivera",
                                               responseStatus: "accepted", isCurrentUser: false, isOrganizer: true)
        let me = GoogleCalendarAttendee(email: "me@example.com", displayName: nil, responseStatus: "accepted",
                                        isCurrentUser: true, isOrganizer: false)
        let mine = [GoogleCalendarAttendee(email: "me@example.com", displayName: nil, responseStatus: "accepted",
                                           isCurrentUser: true, isOrganizer: true),
                    GoogleCalendarAttendee(email: "sam@example.com", displayName: "Sam Rivera",
                                           responseStatus: "accepted", isCurrentUser: false, isOrganizer: false),
                    GoogleCalendarAttendee(email: "pat@example.com", displayName: nil,
                                           responseStatus: "declined", isCurrentUser: false, isOrganizer: false)]
        return GoogleCalendarEvent(
            id: GoogleCalendarIDs.eventInfoID(calendarID: "preview@example.com", eventID: "preview"),
            calendarInfoID: GoogleCalendarIDs.calendarInfoID("preview@example.com"),
            calendarTitle: "Work", calendarColorHex: "#1A73E8",
            access: invitation ? .personalOnly : .full, organizerIsSelf: !invitation, etag: nil,
            isRecurring: recurring, htmlLink: nil, attendees: invitation ? [organizer, me] : (withGuests ? mine : []),
            timeZoneID: TimeZone.current.identifier, originalReminders: .calendarDefault,
            title: invitation ? "Design review" : "Team standup", start: start,
            end: start.addingTimeInterval(30 * 60), isAllDay: false, location: "", notes: "",
            availability: .busy, reminders: .calendarDefault,
            recurrenceRules: recurring ? ["RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR"] : [])
    }
}
#endif

struct GoogleEventEditOutcome {
    var newSeriesInfoID: String?
    var seriesInfoID: String?
    var seriesLinesBefore: [String]?
}

struct GoogleCalendarAttendee: Identifiable, Codable, Equatable, Sendable {
    let email: String
    let displayName: String?
    let responseStatus: String?
    let isCurrentUser: Bool
    let isOrganizer: Bool

    var id: String { email }
}

struct GoogleWindowFetch {
    let window: CalendarEventWindow
    let isComplete: Bool
    let problems: [String]
    var covered: Set<String> = []
    var freshlyCovered: Set<String> = []
    var confirmedEventIDs: Set<String> = []
    var readSequence: UInt64 = 0

    static let nothingConnected = GoogleWindowFetch(window: .empty, isComplete: true, problems: [], covered: [])
}

@MainActor
final class GoogleCalendarService: ObservableObject {
    static let shared = GoogleCalendarService()

    static let eventsScope = GoogleScopes.calendarEvents
    static let calendarListScope = GoogleScopes.calendarList
    private static let requiredScopes = [eventsScope, calendarListScope]
    private static let accountHintKey = "googleCalendar.accountHint.v1"
    private static let log = Logger(subsystem: "com.boris.banana", category: "google")

    @Published private(set) var accounts: [GoogleAccountCredential] = []
    private var heldAccounts: [GoogleAccountCredential] = [] { didSet { joinAccounts() } }
    private var linkedAccounts: [GoogleAccountCredential] = [] { didSet { joinAccounts() } }
    private static let linkedAccountsKey = "googleAccountsLinkedOnService"

    private func joinAccounts() {
        let next = LinkedGoogleAccounts.joined(held: heldAccounts, linked: linkedAccounts)
        if next != accounts { accounts = next }
    }

    private static func rememberedLinkedAccounts() -> [GoogleAccountCredential] {
        UserDefaults.standard.data(forKey: linkedAccountsKey)
            .flatMap { try? JSONDecoder().decode([GoogleAccountCredential].self, from: $0) } ?? []
    }

    func followLinkedAccounts(_ linked: [GoogleAccountCredential]) {
        #if DEBUG
        if CalendarRig.isRequested || SmartScheduleStore.isStoreCapture { return }
        #endif
        guard isConfigured, linked != linkedAccounts else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(linked), forKey: Self.linkedAccountsKey)
        let before = Set(accounts.map(\.id))
        linkedAccounts = linked
        guard Set(accounts.map(\.id)) != before, !isWorking else { return }
        Task { @MainActor in
            await refresh()
            CalendarWriteBack.shared.refreshCalendars()
            OccurrenceStore.shared.requestRecompute(reason: "the account's Google accounts changed")
        }
    }

    @Published private(set) var accountsNeedingReconnect: Set<String> = []

    var hasDegradedSources: Bool {
        !accountsNeedingReconnect.isEmpty || !accountsWithUnreadableCalendars.isEmpty
    }

    @Published private(set) var accountsWithUnreadableCalendars: Set<String> = []

    @Published private(set) var reconnectReasons: [String: String] = [:]

    @Published private(set) var accountsNeedingServiceSignIn: Set<String> = []

    var accountsToSignInAgain: Set<String> { accountsNeedingReconnect.union(accountsNeedingServiceSignIn) }

    func serviceNeedsSignIn(for emails: Set<String>) {
        guard emails != accountsNeedingServiceSignIn else { return }
        accountsNeedingServiceSignIn = emails
    }

    private var eventCache: [String: GoogleEventSync.Snapshot] = [:] {
        didSet { cachedSourceKeys = nil }
    }
    private var cachedSourceKeys: Set<String>?
    private func containsCachedSource(in keys: Set<String>) -> Bool {
        guard !keys.isEmpty else { return false }
        if cachedSourceKeys == nil {
            var result: Set<String> = []
            for (calendarID, cached) in eventCache {
                for event in cached.events {
                    if let id = event.id { result.insert(GoogleBusyBlocks.sourceKey(calendarID: calendarID, eventID: id)) }
                }
            }
            cachedSourceKeys = result
        }
        return cachedSourceKeys?.isDisjoint(with: keys) == false
    }
    private var diskCacheChecked: Set<String> = []

    private var recentOwnWrites: [String: Date] = [:]
    private(set) var newsSerial = 0
    private var lastNewsAt: Date?
    private var newsGate = GoogleEventSync.NewsGate()
    private(set) var lastSyncTrace: [String: String] = [:]

    private func noteOwnWrite(_ eventIDs: String?...) {
        let now = Date()
        recentOwnWrites = GoogleEventSync.pruned(recentOwnWrites, now: now)
        for id in eventIDs.compactMap({ $0 }) { recentOwnWrites[id] = now }
    }

    private static let cacheLifetime: TimeInterval = 45

    private var calendarsLoadedAt: Date?

    var calendarListIsComplete: Bool {
        restorationFinished && calendarsLoadedAt != nil && accountsWithUnreadableCalendars.isEmpty
            && !calendars.isEmpty
    }
    private static let calendarListLifetime: TimeInterval = 10 * 60

    func ensureCalendars() async throws {
        await restoreIfNeeded()
        if calendars.isEmpty { try await loadCalendars() }
    }

    private func loadCalendarsIfStale() async {
        guard GoogleEventSync.calendarListIsStale(loadedAt: calendarsLoadedAt, isEmpty: calendars.isEmpty,
                                                  someUnreadable: !accountsWithUnreadableCalendars.isEmpty,
                                                  now: Date(), lifetime: Self.calendarListLifetime) else {
            return
        }
        if calendars.isEmpty {
            try? await loadCalendars()
        } else {
            refreshCalendarsInBackground()
        }
    }

    private func refreshCalendarsInBackground() {
        guard calendarListTask == nil else { return }
        Task { @MainActor [weak self] in
            try? await self?.loadCalendars()
        }
    }

    nonisolated static func isCalendarGone(_ error: Error) -> Bool {
        if case GoogleCalendarError.api(let status, _) = error { return status == 404 || status == 410 }
        return false
    }

    nonisolated static func refusalStatus(_ error: Error) -> Int? {
        if case GoogleCalendarError.api(let status, _) = error { return status }
        return nil
    }

    func noteCalendarGone() {
        calendarsLoadedAt = nil
    }
    var accountEmail: String? { accounts.last?.email }
    @Published private(set) var suggestedAccountEmail: String?
    @Published private(set) var calendars: [GoogleCalendar] = []
    @Published private(set) var isWorking = false
    @Published private(set) var lastError: String?

    private lazy var cloud = NSUbiquitousKeyValueStore.default
    private var accountHintObserver: NSObjectProtocol?
    private var tokenCache: [String: GoogleTokenMinter.MintedToken] = [:]
    private(set) var restorationFinished = false
    private var restorationTask: Task<Void, Never>?
    private var calendarListTask: Task<Void, Error>?

    var isConfigured: Bool { clientID != nil }

    var isConnected: Bool { !accounts.isEmpty }

    private func account(forCalendarID id: String) -> GoogleAccountCredential? {
        let normalized = id.lowercased()
        if let email = calendars.first(where: { $0.id == id || $0.id.lowercased() == normalized })?.accountEmail {
            return accounts.first { $0.id == email.lowercased() }
        }
        if let direct = accounts.first(where: { $0.id == normalized }) {
            return direct
        }
        return accounts.count == 1 ? accounts.first : nil
    }

    var writableCalendarInfos: [CalendarSourceInfo] {
        calendars
            .filter { $0.isWritable && !$0.isDeleted && !$0.isHidden }
            .map { calendarInfo(for: $0) }
            .sorted(by: Self.calendarInfoSort)
    }

    var writeBackCandidates: [WriteBackDestinations.Calendar] {
        calendars.filter { $0.isWritable && !$0.isDeleted }.map {
            WriteBackDestinations.Calendar(
                infoID: Self.calendarInfoID($0.id),
                titles: [$0.summaryOverride, $0.summary].compactMap { $0 }.filter { !$0.isEmpty },
                accountEmail: $0.accountEmail,
                isOwner: $0.isOwnedByAccount,
                isPrimary: $0.isPrimary)
        }
    }

    var matchableCalendars: [WriteBackDestinations.Calendar] {
        calendars.filter { !$0.isDeleted }.map {
            WriteBackDestinations.Calendar(
                infoID: Self.calendarInfoID($0.id),
                titles: [$0.summaryOverride, $0.summary].compactMap { $0 }.filter { !$0.isEmpty },
                accountEmail: $0.accountEmail,
                isOwner: $0.isOwnedByAccount,
                isPrimary: $0.isPrimary)
        }
    }

    func busyOnLine(_ meeting: MeetingInfo) -> String? {
        guard !meeting.blockingCalendarIDs.isEmpty else { return nil }
        let titles = Dictionary(allCalendarInfos.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let names = meeting.blockingCalendarIDs.compactMap { titles[$0] }
        return names.isEmpty ? nil : "Busy on " + names.joined(separator: ", ")
    }

    var allCalendarInfos: [CalendarSourceInfo] {
        calendars.map { calendarInfo(for: $0) }.sorted(by: Self.calendarInfoSort)
    }

    private var clientID: String? {
        BuildConfig.googleClientID()
    }

    private init() {
        if let clientID {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(
                clientID: clientID,
                serverClientID: BananaService.isAvailable ? BananaService.googleServerClientID : nil)
            linkedAccounts = Self.rememberedLinkedAccounts()
            heldAccounts = Self.storedAccounts()
            joinAccounts()
            if !accounts.isEmpty {
                let cached = GoogleCalendarListDiskCache.load(forAccountIDs: Set(accounts.map(\.id)))
                if !cached.isEmpty {
                    calendars = cached
                }
            }
        }
        observeAccountHint()
        Task { @MainActor [weak self] in
            await self?.restoreIfNeeded()
        }
    }

    private static func storedAccounts() -> [GoogleAccountCredential] {
        #if DEBUG
        if CalendarRig.isRequested { return CalendarRig.accounts }
        #endif
        return GoogleAccountStore.load()
    }

    func restoreIfNeeded() async {
        if restorationFinished { return }
        if let restorationTask {
            await restorationTask.value
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer { self.restorationTask = nil }
            await self.performRestore()
        }
        restorationTask = task
        await task.value
    }

    @discardableResult
    func connect(request: GoogleScopes.SignInRequest = .standard) async -> Set<String>? {
        guard isConfigured else {
            lastError = "Google Calendar isn’t configured for this Banana build."
            return nil
        }
        isWorking = true
        lastError = nil
        defer { isWorking = false }

        do {
            let result = try await interactiveSignIn(hint: accounts.isEmpty ? suggestedAccountEmail : nil, request: request)
            let granted = Set(result.user.grantedScopes ?? [])
            if request != .standard, !Set(GoogleScopes.Permission.calendar.scopes).isSubset(of: granted) {
                lastError = "Allow Calendar access in Google to connect your calendars."
                return nil
            }
            try accept(result.user)
            if let email = result.user.profile?.email {
                #if !BANANA_PUBLIC
                cancelVoicePurge(accounts: [email])
                #endif
            }
            await BananaAccount.shared.googleSignedIn(code: result.serverAuthCode)
            if let email = result.user.profile?.email { await grantChanged(email: email) }
            try await loadCalendars()
            Telemetry.shared.record(.feature(.calendarConnected))
            return granted
        } catch is CancellationError {
        } catch {
            lastError = Self.friendlyMessage(for: error)
            Telemetry.shared.record(.failure(.googleSignIn))
        }
        return nil
    }

    enum ReconnectOutcome: Equatable {
        case connected(Set<String>)
        case cancelled
        case differentAccount
        case failed
    }

    @discardableResult
    func reconnect(email: String) async -> ReconnectOutcome {
        guard isConfigured else {
            lastError = "Google Calendar isn’t configured for this Banana build."
            return .failed
        }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        do {
            let result = try await interactiveSignIn(hint: email)
            guard let signedIn = result.user.profile?.email,
                  signedIn.lowercased() == email.lowercased() else {
                lastError = "That signed in as \(result.user.profile?.email ?? "another account"). Use “Add another Google account” for a different one."
                return .differentAccount
            }
            try accept(result.user)
            accountsNeedingReconnect.remove(email.lowercased())
            reconnectReasons[email.lowercased()] = nil
            tokenCache[email.lowercased()] = nil
            #if !BANANA_PUBLIC
            cancelVoicePurge(accounts: [email])
            #endif
            await BananaAccount.shared.googleSignedIn(code: result.serverAuthCode)
            await grantChanged(email: email)
            do { try await loadCalendars() } catch { lastError = Self.friendlyMessage(for: error) }
            return .connected(Set(result.user.grantedScopes ?? []))
        } catch is CancellationError {
            return .cancelled
        } catch {
            lastError = Self.friendlyMessage(for: error)
            return .failed
        }
    }

    func grantChanged(email: String) async {
        #if !BANANA_PUBLIC
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.allows("email"),
              BananaAccount.shared.account?.google.first(where: { $0.email.lowercased() == email.lowercased() })?.capabilities?.mailModify == true
        else { return }
        await MailSenderImages.shared.permissionsDidChange()
        NotificationCenter.default.post(name: MailSenderImages.permissionsChanged, object: nil)
        #endif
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

    private func sweepVoicePurges() {
        #if os(macOS) && BANANA_AI
        MailVoiceAdapterManager.shared.sweepExpiredPurges()
        #else
        _ = try? MailVoiceDataRetention.shared.purgeExpired()
        #endif
    }
    #endif

    func identityToken(forEmail email: String) async throws -> String {
        guard let account = accounts.first(where: { $0.id == email.lowercased() }),
              account.hasLocalRefreshToken,
              let clientID else {
            throw GoogleCalendarError.notConnected
        }
        let minted = try await GoogleTokenMinter.mint(refreshToken: account.refreshToken, clientID: clientID)
        tokenCache[account.id] = minted
        guard let idToken = minted.idToken else { throw GoogleCalendarError.notConnected }
        return idToken
    }

    func openWatch(calendarID: String, email: String, channelID: String, token: String,
                   address: String, ttlSeconds: Int) async throws -> (resourceID: String, expiration: Date) {
        guard let account = accounts.first(where: { $0.id == email.lowercased() }) else { throw GoogleCalendarError.notConnected }
        let url = URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(Self.pathComponent(calendarID))/events/watch")!
        let body = try JSONSerialization.data(withJSONObject: [
            "id": channelID, "type": "web_hook", "address": address, "token": token,
            "params": ["ttl": String(ttlSeconds)],
        ])
        let data: Data
        do { data = try await watchCall(url: url, body: body, account: account) }
        catch GoogleCalendarError.api(status: 400, let message) where message?.localizedCaseInsensitiveContains("not supported") == true {
            throw CalendarWatchUnsupported()
        }
        struct Answer: Decodable { let resourceId: String; let expiration: String? }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw GoogleCalendarError.malformedResponse }
        let ms = answer.expiration.flatMap(Double.init) ?? (Date().timeIntervalSince1970 + Double(ttlSeconds)) * 1000
        return (answer.resourceId, Date(timeIntervalSince1970: ms / 1000))
    }

    func closeWatch(channelID: String, resourceID: String, email: String) async {
        guard let account = accounts.first(where: { $0.id == email.lowercased() }),
              let body = try? JSONSerialization.data(withJSONObject: ["id": channelID, "resourceId": resourceID]) else { return }
        _ = try? await watchCall(url: URL(string: "https://www.googleapis.com/calendar/v3/channels/stop")!, body: body, account: account)
    }

    private func watchCall(url: URL, body: Data, account: GoogleAccountCredential) async throws -> Data {
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("Bearer \(try await accessToken(for: account))", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GoogleCalendarError.malformedResponse }
            if http.statusCode == 401, attempt == 1 { tokenCache[account.id] = nil; continue }
            if http.statusCode == 404, url.decodedPathWithoutTrailingSlashes.hasSuffix("/channels/stop") { return data }
            guard (200..<300).contains(http.statusCode) else {
                let message = (try? JSONDecoder().decode(GoogleAPIErrorEnvelope.self, from: data))?.error.message
                throw GoogleCalendarError.api(status: http.statusCode, message: message)
            }
            return data
        }
    }

    func freshSignInCode(hint: String?) async throws -> String {
        let result = try await interactiveSignIn(hint: hint, askAgain: false)
        guard let code = result.serverAuthCode else { throw GoogleCalendarError.notConnected }
        return code
    }

    func disconnect() async {
        let disconnectedEmails = accounts.map(\.email)
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        for account in accounts { await BananaAccount.shared.googleDisconnected(email: account.email) }
        await BananaAccount.shared.signOut()
        #if !PI_DEVELOPMENT
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                GIDSignIn.sharedInstance.disconnect { error in
                    if let error { continuation.resume(throwing: Self.signInFailure(error)) }
                    else { continuation.resume(returning: ()) }
                }
            }
        } catch {
            GIDSignIn.sharedInstance.signOut()
            if !GoogleScopes.revokeFoundGrantGone(error) { lastError = Self.friendlyMessage(for: error) }
        }
        #endif
        GoogleAccountStore.removeAll()
        GoogleCalendarListDiskCache.clear()
        UserDefaults.standard.removeObject(forKey: Self.linkedAccountsKey)
        linkedAccounts = []
        heldAccounts = []
        calendars = []
        tokenCache = [:]
        eventCache = [:]
        coreFreshness.reset()
        coreFailures = [:]
        accountsNeedingReconnect = []
        accountsNeedingServiceSignIn = []
        accountsWithUnreadableCalendars = []
        reconnectReasons = [:]
        restorationFinished = true
        clearAccountHint()
        #if !BANANA_PUBLIC
        scheduleVoicePurgeAll(accounts: disconnectedEmails)
        #endif
    }

    @discardableResult
    func adoptAccountsFromStore() -> Bool {
        let stored = Self.storedAccounts()
        let known = Set(heldAccounts.map(\.id))
        let added = stored.filter { !known.contains($0.id) }
        let retired = Set(stored.filter { $0.cloudOnly == true }.map(\.id))
        let changed = heldAccounts.contains { retired.contains($0.id) && $0.cloudOnly != true }
        guard !added.isEmpty || changed else { return false }
        for email in retired {
            heldAccounts = GoogleAccountStore.retiringDirectAccess(heldAccounts, email: email)
            tokenCache[email] = nil
        }
        heldAccounts += added
        #if !BANANA_PUBLIC
        if !added.isEmpty {
            cancelVoicePurge(accounts: added.map(\.email))
        }
        #endif
        return true
    }

    func retireDirectAccessAfterCloudRead(email: String) throws {
        guard accounts.contains(where: { $0.id == email.lowercased() && $0.cloudOnly != true }) else { return }
        guard GoogleAccountStore.retireDirectAccess(email: email) else {
            throw CalendarEventCreationError.saveFailed("Cloud is connected, but the old device credential could not be removed.")
        }
        heldAccounts = GoogleAccountStore.retiringDirectAccess(heldAccounts, email: email)
        tokenCache[email.lowercased()] = nil
        accountsNeedingReconnect.remove(email.lowercased())
        reconnectReasons[email.lowercased()] = nil
    }

    func refresh() async {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return }
        #endif
        await restoreIfNeeded()
        adoptAccountsFromStore()
        guard isConnected else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        do {
            try await loadCalendars()
        } catch CloudCalendarSnapshot.Failure.contextChanged {
            do {
                try await loadCalendars()
            } catch is CancellationError {
            } catch {
                lastError = Self.friendlyMessage(for: error)
            }
        } catch is CancellationError {
        } catch {
            lastError = Self.friendlyMessage(for: error)
        }
    }

    func meetings(from start: Date, to end: Date, excluding excludedIDs: Set<String>) async -> [MeetingInfo] {
        await windowFetch(from: start, to: end, excluding: excludedIDs).window.meetings
    }

    func windowFetch(from start: Date, to end: Date,
                     excluding excludedIDs: Set<String>,
                     allDay: AllDayEvents.Choice? = nil, account: String? = nil) async -> GoogleWindowFetch {
        guard end > start else { return .nothingConnected }
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return .nothingConnected }
        #endif
        if let account {
            return await composerWindowFetch(from: start, to: end, excluding: excludedIDs, allDay: allDay, account: account)
        }
        let began = Date()
        await restoreIfNeeded()
        guard isConnected else { return .nothingConnected }
        let restored = Date()
        await loadCalendarsIfStale()
        let listed = Date()
        defer {
            let done = Date()
            if done.timeIntervalSince(began) > 1.5 {
                let ms = { (a: Date, b: Date) in Int(b.timeIntervalSince(a) * 1000) }
                PlaybackDiagnostics.shared.log(
                    "📅 google read",
                    "\(ms(began, done))ms — sign-in \(ms(began, restored)) · lists \(ms(restored, listed)) · calendars \(ms(listed, done)) (\(calendars.count))")
            }
        }
        let readable = calendars.filter { !$0.isDeleted && !$0.isHidden }
        let included = readable.filter { calendar in
            !excludedIDs.contains(Self.calendarInfoID(calendar.id)) &&
                (account == nil || calendar.accountEmail.lowercased() == account)
        }

        var fetched: [GoogleFetchedEvent] = []
        var problems: [String] = []
        var failures: [(calendar: String, message: String)] = []
        var covered: Set<String> = []
        var freshlyCovered: Set<String> = []
        var complete = !hasDegradedSources
        if !accountsNeedingReconnect.isEmpty {
            problems.append("signed out: \(PlaybackDiagnostics.personal(accountsNeedingReconnect.sorted().joined(separator: ", ")))")
        }
        if !accountsWithUnreadableCalendars.isEmpty {
            problems.append("calendar list unreadable: \(PlaybackDiagnostics.personal(accountsWithUnreadableCalendars.sorted().joined(separator: ", ")))")
        }
        let accountProblems = problems.count

        let core = Self.coreWindow(now: Date())
        let sequence: UInt64
        if core.start <= start && core.end >= end {
            await refreshCoreRead(readable, window: core)
            sequence = coreReadSequence
            for calendar in included {
                if let failure = coreFailures[calendar.id] {
                    complete = false
                    problems.append("\(PlaybackDiagnostics.personal(calendar.displayTitle)): \(failure)")
                    failures.append((calendar.displayTitle, failure))
                    let fallback = lastKnownGood(calendar.id, from: core.start, to: core.end)
                    if let fallback { fetched += fallback; covered.insert(Self.calendarInfoID(calendar.id)) }
                } else if let cached = eventCache[calendar.id] {
                    fetched += cached.events.map { GoogleFetchedEvent(calendarID: calendar.id, event: $0) }
                    covered.insert(Self.calendarInfoID(calendar.id))
                    freshlyCovered.insert(Self.calendarInfoID(calendar.id))
                } else {
                    complete = false
                    problems.append("\(PlaybackDiagnostics.personal(calendar.displayTitle)): missing from the shared read")
                    failures.append((calendar.displayTitle, "Not read yet."))
                }
            }
        } else {
            let results = await readCalendars(included, from: start, to: end)
            readSequenceCounter &+= 1
            sequence = readSequenceCounter
            for calendar in included {
                switch results[calendar.id] {
                case .success(let events):
                    fetched += events.map { GoogleFetchedEvent(calendarID: calendar.id, event: $0) }
                    covered.insert(Self.calendarInfoID(calendar.id))
                    freshlyCovered.insert(Self.calendarInfoID(calendar.id))
                case .failure(let error):
                    complete = false
                    problems.append("\(PlaybackDiagnostics.personal(calendar.displayTitle)): \(Self.friendlyMessage(for: error))")
                    failures.append((calendar.displayTitle, Self.friendlyMessage(for: error)))
                    if let fallback = lastKnownGood(calendar.id, from: start, to: end) {
                        fetched += fallback
                        covered.insert(Self.calendarInfoID(calendar.id))
                    }
                case nil:
                    complete = false
                }
            }
        }

        if problems.isEmpty { lastError = nil } else {
            let shown = Array(problems.prefix(accountProblems)) + CalendarReadProblems.summary(failures, calendars: included.count)
            lastError = shown.joined(separator: "; ")
            Self.log.error("[google] incomplete read — \(problems.joined(separator: "; "), privacy: .public)")
        }
        let summary = problems.sorted().joined(separator: "; ")
        if summary != lastJournaledProblems {
            lastJournaledProblems = summary
            if !summary.isEmpty {
                PlaybackDiagnostics.shared.log("calendar read incomplete", summary)
            }
        }
        let (window, confirmedEventIDs) = await buildCalendarWindowWithConfirmed(
            fetched, included: included, from: start, to: end, allDay: allDay)
        return GoogleWindowFetch(window: window, isComplete: complete, problems: problems,
                                 covered: covered, freshlyCovered: freshlyCovered,
                                 confirmedEventIDs: confirmedEventIDs, readSequence: sequence)
    }

    func availabilityCalendars(for account: String) async -> [GoogleCalendar] {
        let address = account.lowercased()
        guard !address.isEmpty, NetworkMonitor.shared.isOnline else { return [] }
        await restoreIfNeeded()
        guard !Task.isCancelled, let credential = accounts.first(where: { $0.id == address }) else { return [] }
        await ensureCloudCalendarAccess(for: [address])
        let context = FeatureAccessStore.shared.calendarReadContext
        guard !Task.isCancelled, accounts.contains(credential), !accountsToSignInAgain.contains(address),
              let list = try? await calendars(for: credential, explicitCoverage: true),
              !Task.isCancelled, NetworkMonitor.shared.isOnline, accounts.contains(credential),
              !accountsToSignInAgain.contains(address), context == FeatureAccessStore.shared.calendarReadContext else { return [] }
        return list.sorted(by: GoogleCalendar.displayOrder)
    }

    func busyTimes(in range: DateInterval, account: String, calendars ids: Set<String>,
                   omitting eventID: String? = nil) async -> [DateInterval]? {
        guard !ids.isEmpty, range.duration > 0, NetworkMonitor.shared.isOnline else { return nil }
        let settings = SmartScheduleStore.shared.settings
        let fetch = await composerWindowFetch(from: range.start, to: range.end, excluding: settings.excludedCalendarIDs,
                                               allDay: settings.allDayChoice, account: account.lowercased(),
                                               only: ids, omitting: eventID)
        let current = SmartScheduleStore.shared.settings
        guard !Task.isCancelled, NetworkMonitor.shared.isOnline, fetch.isComplete,
              current.excludedCalendarIDs == settings.excludedCalendarIDs,
              current.allDayChoice == settings.allDayChoice,
              current.calendarBlockingOverrides == settings.calendarBlockingOverrides,
              fetch.covered == Set(ids.map(GoogleCalendarIDs.calendarInfoID)) else { return nil }
        return fetch.window.busyIntervals.compactMap { block in
            guard block.start < block.end else { return nil }
            return DateInterval(start: block.start, end: block.end)
        }
    }

    private func composerWindowFetch(from start: Date, to end: Date, excluding excludedIDs: Set<String>,
                                     allDay: AllDayEvents.Choice?, account: String, only ids: Set<String>? = nil,
                                     omitting eventID: String? = nil) async -> GoogleWindowFetch {
        let incomplete = GoogleWindowFetch(window: .empty, isComplete: false, problems: ["Incomplete account calendar coverage"], covered: [])
        guard restorationFinished, !account.isEmpty,
              let credential = accounts.first(where: { $0.id == account }),
              !accountsNeedingReconnect.contains(account) else { return incomplete }
        let context = FeatureAccessStore.shared.calendarReadContext
        do {
            let authorization: GoogleCalendarReadAuthorization
            if let context {
                authorization = .cloud(email: credential.email, context: context)
            } else {
                guard credential.cloudOnly != true,
                      !(try await BananaAccount.requiresCloudCalendar(email: credential.email)) else { return incomplete }
                authorization = .direct(try await accessToken(for: credential))
            }
            let listed = try await calendars(for: credential, explicitCoverage: true)
            let included = listed.filter {
                $0.isVisible(for: account, excluding: excludedIDs) && (ids?.contains($0.id) ?? true)
            }
            if let ids {
                let overrides = SmartScheduleStore.shared.settings.calendarBlockingOverrides
                guard Set(included.map(\.id)) == ids,
                      included.allSatisfy({ $0.blocksTime(overrides: overrides) }) else { return incomplete }
            }
            let eventReaderRoles: Set<String> = ["owner", "writer", "reader"]
            guard !included.isEmpty, included.allSatisfy({ eventReaderRoles.contains($0.accessRole ?? "") }),
                  Set(included.map(\.id)).count == included.count,
                  context == FeatureAccessStore.shared.calendarReadContext,
                  accounts.contains(credential), !accountsNeedingReconnect.contains(account) else { return incomplete }
            let fetched = try await withThrowingTaskGroup(of: [GoogleFetchedEvent].self) { group in
                for calendar in included {
                    let id = calendar.id, url = Self.eventsListURL(calendarID: calendar.id, from: start, to: end)
                    group.addTask {
                        let events = try await Self.fetchAllPages(firstPage: url, authorization: authorization, explicitCoverage: true).events
                        guard events.allSatisfy({ $0.status == "cancelled" || $0.transparency == "transparent" ||
                            ($0.id?.isEmpty == false && GoogleCalendarDates.range(of: $0) != nil) }) else {
                            throw GoogleCalendarError.malformedResponse
                        }
                        return events.compactMap { event in
                            if let eventID, let raw = event.id,
                               GoogleCalendarIDs.eventInfoID(calendarID: id, eventID: raw) == eventID { return nil }
                            return GoogleFetchedEvent(calendarID: id, event: event)
                        }
                    }
                }
                var result: [GoogleFetchedEvent] = []
                for try await values in group { result += values }
                return result
            }
            try Task.checkCancellation()
            let window = await buildCalendarWindow(fetched, included: included, from: start, to: end, allDay: allDay)
            guard context == FeatureAccessStore.shared.calendarReadContext,
                  accounts.contains(credential), !accountsNeedingReconnect.contains(account) else { return incomplete }
            return GoogleWindowFetch(window: window, isComplete: true, problems: [],
                                     covered: Set(included.map { Self.calendarInfoID($0.id) }))
        } catch { return incomplete }
    }

    private func buildCalendarWindow(_ fetched: [GoogleFetchedEvent], included: [GoogleCalendar],
                                     from start: Date, to end: Date, allDay: AllDayEvents.Choice?) async -> CalendarEventWindow {
        await buildCalendarWindowWithConfirmed(fetched, included: included, from: start, to: end, allDay: allDay).window
    }

    private func buildCalendarWindowWithConfirmed(_ fetched: [GoogleFetchedEvent], included: [GoogleCalendar],
                                                  from start: Date, to end: Date,
                                                  allDay: AllDayEvents.Choice?) async -> (window: CalendarEventWindow, confirmedEventIDs: Set<String>) {
        let allDayIDs = allDay.map { choice in
            Set(included.filter {
                AllDayEvents.shows(calendarID: $0.id, isOwner: $0.isOwnedByAccount,
                                   hidden: choice.hidden, shown: choice.shown)
            }.map(\.id))
        } ?? []
        let choice = allDay ?? .init()
        let read = fetched
        let hiddenSharedAvailabilityCalendarIDs = SmartScheduleStore.shared.settings.hiddenSharedAvailabilityCalendarIDs
        let roles = GoogleEventWindowBuilder.CalendarRoles(
            included, blockingOverrides: SmartScheduleStore.shared.settings.calendarBlockingOverrides)
        let blockingCalendarIDs = roles.blocking
        let ownedCalendarIDs = roles.owned
        let calendarOwners = roles.owners
        return await Task.detached(priority: .userInitiated) {
            let sliced = read.filter { item in
                guard let span = GoogleCalendarDates.range(of: item.event) else { return false }
                return span.end > start && span.start < end
            }
            var confirmed: Set<String> = []
            for item in read where item.event.status != "cancelled" {
                if let id = item.event.id {
                    confirmed.insert(GoogleCalendarIDs.eventInfoID(calendarID: item.calendarID, eventID: id))
                }
                if let masterID = item.event.recurringEventId {
                    confirmed.insert(GoogleCalendarIDs.eventInfoID(calendarID: item.calendarID, eventID: masterID))
                }
            }
            let built = GoogleEventWindowBuilder.window(from: sliced, allDayCalendarIDs: allDayIDs,
                                                        allDayChoice: choice, ownedCalendarIDs: ownedCalendarIDs,
                                                        calendarOwners: calendarOwners, blockingCalendarIDs: blockingCalendarIDs,
                                                        hiddenSharedAvailabilityCalendarIDs: hiddenSharedAvailabilityCalendarIDs)
            return (built, confirmed)
        }.value
    }

    private var lastJournaledProblems = ""
    private var lastUnownedOwnerRoleTitles: [String] = []

    private var coreFailures: [String: String] = [:]
    private var coreFreshness = GoogleEventSync.CoreReadFreshness()
    private var readSequenceCounter: UInt64 = 0
    private var coreReadSequence: UInt64 = 0
    private let coreReads = SharedRead()

    private func refreshCoreRead(_ readable: [GoogleCalendar], window: (start: Date, end: Date),
                                 force: Bool = false) async {
        let ids = Set(readable.map(\.id))
        await coreReads.run(after: {
            await ensureCloudCalendarAccess(for: readable.map(\.accountEmail))
        }, if: {
            force || !coreFreshness.isFresh(for: ids, context: FeatureAccessStore.shared.calendarReadContext,
                                            now: Date(), lifetime: Self.cacheLifetime)
                || !readable.allSatisfy({ isAnswered($0.id, window: window) })
        }) { [weak self] in
            guard let self else { return }
            let startedAt = Date()
            let readContext = FeatureAccessStore.shared.calendarReadContext
            let freshnessToken = self.coreFreshness.beginRead(at: startedAt, context: readContext)
            let dirtyIDs = self.coreFreshness.dirtyCalendarIDs
            await self.loadDiskSnapshots(for: readable.map(\.id))
            let results = await self.syncCalendars(readable, window: window, dirtyCalendarIDs: dirtyIDs)
            guard readContext == FeatureAccessStore.shared.calendarReadContext else {
                self.coreFailures = Dictionary(uniqueKeysWithValues: readable.map { ($0.id, "Account changed during Calendar read") })
                self.coreFreshness.invalidate()
                return
            }
            var failures: [String: String] = [:]
            var succeededIDs: Set<String> = []
            var toSave: [(String, GoogleEventSync.Snapshot)] = []
            var eventNews = false
            var copyNews = false
            let ownWrites = self.recentOwnWrites
            for calendar in readable {
                switch results[calendar.id] {
                case .success(let outcome):
                    succeededIDs.insert(calendar.id)
                    let invalidatedDuringRead = self.coreFreshness.generation != freshnessToken.generation
                        && self.coreFreshness.dirtyCalendarIDs.contains(calendar.id)
                        && self.eventCache[calendar.id] != nil
                    let before = self.eventCache[calendar.id]?.events ?? []
                    if !invalidatedDuringRead {
                        self.eventCache[calendar.id] = outcome.snapshot
                        if !outcome.changedIDs.isEmpty || outcome.wasFullRead {
                            toSave.append((calendar.id, outcome.snapshot))
                        }
                    }
                    let foreign = outcome.hadBaseline
                        ? GoogleEventSync.foreignIDs(outcome.changedIDs, ownWrites: ownWrites, now: startedAt) : []
                    if !foreign.isEmpty {
                        let copies = GoogleEventSync.bananaCopyIDs(foreign, before: before, after: outcome.snapshot.events)
                        if copies.count < foreign.count { eventNews = true } else { copyNews = true }
                        let titles = outcome.snapshot.events.filter { foreign.contains($0.id ?? "") }
                            .prefix(3).map { $0.summary ?? "?" }
                        PlaybackDiagnostics.shared.log("calendar news",
                            "\(PlaybackDiagnostics.personal(calendar.displayTitle)): \(outcome.changedIDs.count) changed, \(foreign.count) not ours (\(copies.count) Banana copies), \(outcome.wasFullRead ? "full" : "incremental") — \(PlaybackDiagnostics.personal(titles.joined(separator: " | ")))")
                    }
                case .failure(let error):
                    failures[calendar.id] = Self.friendlyMessage(for: error)
                case nil:
                    failures[calendar.id] = "no answer from the read"
                }
            }
            if self.newsGate.admit(events: eventNews, copies: copyNews, now: startedAt) {
                self.lastNewsAt = startedAt
                self.newsSerial += 1
            } else if copyNews {
                PlaybackDiagnostics.shared.log("calendar news", "only Banana copies changed; held for the next look")
            }
            if !toSave.isEmpty {
                Task.detached(priority: .utility) {
                    for (id, snapshot) in toSave { GoogleEventDiskCache.save(snapshot, calendarID: id) }
                }
            }
            self.readSequenceCounter &+= 1
            self.coreReadSequence = self.readSequenceCounter
            self.coreFailures = failures
            self.coreFreshness.finishRead(freshnessToken, covered: ids, succeeded: succeededIDs)
        }
    }

    private(set) var lastReadTrace = ""

    func writableCalendarEvents() async -> (events: [GoogleFetchedEvent], complete: Bool) {
        await restoreIfNeeded()
        await loadCalendarsIfStale()
        let writable = calendars.filter { $0.isWritable && !$0.isDeleted }
        let core = Self.coreWindow(now: Date())
        await refreshCoreRead(calendars.filter { !$0.isDeleted && !$0.isHidden } + writable.filter(\.isHidden),
                              window: core)
        var events: [GoogleFetchedEvent] = []
        var complete = !hasDegradedSources
        for calendar in writable {
            if coreFailures[calendar.id] != nil { complete = false }
            events += (eventCache[calendar.id]?.events ?? []).map {
                GoogleFetchedEvent(calendarID: calendar.id, event: $0)
            }
        }
        return (events, complete)
    }

    func calendarReconciliationReport(from start: Date, to end: Date, excluding excludedIDs: Set<String>) -> String {
        let included = calendars.filter { !$0.isDeleted && !$0.isHidden && !excludedIDs.contains(Self.calendarInfoID($0.id)) }
        let fetched = included.flatMap { calendar in
            (eventCache[calendar.id]?.events ?? []).compactMap { event -> GoogleFetchedEvent? in
                guard let range = GoogleCalendarDates.range(of: event), range.end > start, range.start < end else { return nil }
                return GoogleFetchedEvent(calendarID: calendar.id, event: event)
            }
        }
        let missing = included.filter { eventCache[$0.id] == nil || coreFailures[$0.id] != nil }.count
        return GoogleEventWindowBuilder.reconciliationReport(fetched, calendars: included)
            + "\nCalendars missing or using a failed read: \(missing)"
    }

    func diagnoseSharing(with viewerEmail: String) async -> [String] {
        struct Page: Decodable {
            struct Rule: Decodable {
                struct Scope: Decodable { let type: String; let value: String? }
                let scope: Scope
                let role: String
            }
            let items: [Rule]?
            let nextPageToken: String?
        }
        let viewer = viewerEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard viewer.contains("@") else { return ["Supply a viewer email; no requests made."] }
        let domain = viewer.split(separator: "@").last.map(String.init) ?? ""
        var lines: [String] = []
        for calendar in calendars where calendar.isOwnedByAccount && !calendar.isDeleted {
            var roles: [String] = [], groups = 0, pageToken: String?
            do {
                repeat {
                    var url = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/\(Self.pathComponent(calendar.id))/acl")!
                    url.queryItems = [.init(name: "maxResults", value: "250"),
                                      .init(name: "fields", value: "items(scope(type,value),role),nextPageToken")]
                    if let pageToken { url.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
                    let page: Page = try await request(url: url.url!, account: account(forCalendarID: calendar.id))
                    for rule in page.items ?? [] where rule.role != "none" {
                        let value = rule.scope.value?.lowercased()
                        if rule.scope.type == "user" && value == viewer { roles.append("direct=\(rule.role)") }
                        if rule.scope.type == "domain" && value == domain { roles.append("domain=\(rule.role)") }
                        if rule.scope.type == "default" { roles.append("public=\(rule.role)") }
                        if rule.scope.type == "group" { groups += 1 }
                    }
                    pageToken = page.nextPageToken
                } while pageToken != nil
                lines.append("\(calendar.displayTitle) [\(calendar.accountEmail)]: \(roles.isEmpty ? "no direct/domain/public grant" : roles.joined(separator: ", ")); group grants with unverified membership=\(groups)")
            } catch {
                lines.append("\(calendar.displayTitle) [\(calendar.accountEmail)]: sharing UNKNOWN — \(Self.friendlyMessage(for: error))")
            }
        }
        return lines
    }

    func diagnoseReads(from start: Date, to end: Date) async -> [String] {
        let readable = calendars.filter { !$0.isDeleted && !$0.isHidden }
        let results = await readCalendars(readable, from: start, to: end)
        var lines = ["direct read of \(readable.count) calendar(s), \(results.count) answer(s); shared read: fetched \(coreFreshness.fetchedAt.map { "\(Int(-$0.timeIntervalSinceNow))s ago" } ?? "never"), covering \(coreFreshness.coveredCalendarIDs.count), failures \(coreFailures.count), cached \(eventCache.count)"]
        for calendar in readable {
            switch results[calendar.id] {
            case .success(let events): lines.append("  \(calendar.displayTitle): \(events.count) event(s)")
            case .failure(let error): lines.append("  \(calendar.displayTitle): FAILED \(String(describing: error))")
            case nil: lines.append("  \(calendar.displayTitle): NO RESULT")
            }
        }
        lines.append("  trace: \(lastReadTrace)")
        return lines
    }

    func diagnoseSync() async -> [String] {
        var lines: [String] = []
        let readable = calendars.filter { !$0.isDeleted && !$0.isHidden }
        let window = Self.coreWindow(now: Date())
        for round in 1...3 {
            let began = Date()
            let changed = await hasChanges(since: began.addingTimeInterval(-1), excluding: [])
            lines.append("round \(round): \(String(format: "%.2f", -began.timeIntervalSinceNow))s, news: \(changed.map(String.init(describing:)) ?? "unknown")")
            for calendar in readable {
                lines.append("  \(calendar.displayTitle): \(lastSyncTrace[calendar.id] ?? "no trace")")
            }
        }
        let direct = await readCalendars(readable, from: window.start, to: window.end)
        var mismatches = 0
        for calendar in readable {
            guard case .success(let truth)? = direct[calendar.id] else {
                lines.append("  \(calendar.displayTitle): direct read failed")
                continue
            }
            let inWindow: (GoogleEvent) -> Bool = { event in
                guard let span = GoogleCalendarDates.range(of: event) else { return false }
                return span.end > window.start && span.start < window.end
            }
            let synced = Set((eventCache[calendar.id]?.events ?? []).filter(inWindow).compactMap(\.id))
            let expected = Set(truth.filter { $0.status != "cancelled" }.filter(inWindow).compactMap(\.id))
            if synced != expected {
                mismatches += 1
                lines.append("  MISMATCH \(calendar.displayTitle): synced \(synced.count), direct \(expected.count), missing \(expected.subtracting(synced).count), extra \(synced.subtracting(expected).count)")
            }
        }
        lines.append("compared \(readable.count) calendar(s) with a direct read: \(mismatches) mismatch(es)")
        return lines
    }

    private func isAnswered(_ calendarID: String, window: (start: Date, end: Date)) -> Bool {
        if coreFailures[calendarID] != nil { return true }
        guard let cached = eventCache[calendarID] else { return false }
        return cached.covers(window.start, window.end)
    }

    private func readCalendars(_ calendars: [GoogleCalendar], from start: Date,
                               to end: Date) async -> [String: Result<[GoogleEvent], Error>] {
        await ensureCloudCalendarAccess(for: calendars.map(\.accountEmail))
        var results: [String: Result<[GoogleEvent], Error>] = [:]
        let readContext = FeatureAccessStore.shared.calendarReadContext
        var requests: [(id: String, url: URL, authorization: GoogleCalendarReadAuthorization)] = []
        for calendar in calendars {
            do {
                let authorization = try await readAuthorization(calendar: calendar)
                requests.append((calendar.id, Self.eventsListURL(calendarID: calendar.id,
                                                                 from: start, to: end), authorization))
            } catch {
                results[calendar.id] = .failure(error)
            }
        }
        let running = requests.map { request in
            (request.id, Task.detached(priority: .userInitiated) { () -> Result<[GoogleEvent], Error> in
                do {
                    return .success(try await Self.fetchAllEvents(firstPage: request.url,
                                                                 authorization: request.authorization))
                } catch {
                    return .failure(error)
                }
            })
        }
        var fetched: [(String, Result<[GoogleEvent], Error>)] = []
        for (id, task) in running {
            fetched.append((id, await task.value))
        }
        guard readContext == FeatureAccessStore.shared.calendarReadContext else {
            return Dictionary(uniqueKeysWithValues: calendars.map { ($0.id, .failure(CloudCalendarSnapshot.Failure.contextChanged)) })
        }
        lastReadTrace = "calendars \(calendars.count), token failures \(results.count), requests \(requests.count), answers \(fetched.count)"
        for (id, result) in fetched {
            if case .failure(let error) = result, Self.isCalendarGone(error) {
                Self.log.notice("[google] calendar \(id, privacy: .public) no longer exists — reloading the list")
                calendarsLoadedAt = nil
            }
            if case .failure(GoogleCalendarError.api(status: 401, _)) = result,
               let owner = account(forCalendarID: id) {
                tokenCache[owner.id] = nil
            }
            results[id] = result
        }
        return results
    }

    private func lastKnownGood(_ calendarID: String, from start: Date, to end: Date) -> [GoogleFetchedEvent]? {
        guard let cached = eventCache[calendarID], GoogleEventSync.overlaps(cached, start, end) else { return nil }
        return cached.events.map { GoogleFetchedEvent(calendarID: calendarID, event: $0) }
    }

    private static func coreWindow(now: Date) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -8, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: OccurrenceStore.writeBackTravelHorizonDays + 16, to: today) ?? today
        return (start, end)
    }

    func invalidateEventCache(calendarID: String? = nil) {
        coreFreshness.invalidate(calendarID: calendarID)
    }

    func newsSerialAfterRefreshing(excluding excludedIDs: Set<String>) async -> Int? {
        await restoreIfNeeded()
        guard isConnected else { return newsSerial }
        await loadCalendarsIfStale()
        let readable = calendars.filter { !$0.isDeleted && !$0.isHidden }
        let included = readable.filter { !excludedIDs.contains(Self.calendarInfoID($0.id)) }
        await refreshCoreRead(readable, window: Self.coreWindow(now: Date()), force: true)
        guard included.contains(where: { coreFailures[$0.id] == nil }) else { return nil }
        return newsSerial
    }

    func hasChanges(since date: Date, excluding excludedIDs: Set<String>) async -> Bool? {
        await restoreIfNeeded()
        guard isConnected else { return false }
        await loadCalendarsIfStale()
        let readable = calendars.filter { !$0.isDeleted && !$0.isHidden }
        let included = readable.filter { !excludedIDs.contains(Self.calendarInfoID($0.id)) }
        await refreshCoreRead(readable, window: Self.coreWindow(now: Date()), force: true)
        guard included.contains(where: { coreFailures[$0.id] == nil }) else { return nil }
        return (lastNewsAt ?? .distantPast) > date
    }

    private static func eventsListURL(calendarID: String, from start: Date, to end: Date) -> URL {
        var components = URLComponents(url: eventsURL(calendarID: calendarID),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: rfc3339(start)),
            URLQueryItem(name: "timeMax", value: rfc3339(end)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "2500"),
        ]
        return components.url!
    }

    nonisolated private static func fetchAllEvents(firstPage: URL, authorization: GoogleCalendarReadAuthorization) async throws -> [GoogleEvent] {
        try await fetchAllPages(firstPage: firstPage, authorization: authorization).events
    }

    nonisolated private static func fetchAllPages(firstPage: URL, authorization: GoogleCalendarReadAuthorization, explicitCoverage: Bool = false) async throws
        -> (events: [GoogleEvent], syncToken: String?) {
        var events: [GoogleEvent] = []
        var syncToken: String?
        var seenPageTokens: Set<String> = []
        var pageToken: String?
        repeat {
            var url = firstPage
            if let pageToken,
               var components = URLComponents(url: firstPage, resolvingAgainstBaseURL: false) {
                components.queryItems = (components.queryItems ?? [])
                    + [URLQueryItem(name: "pageToken", value: pageToken)]
                url = components.url ?? firstPage
            }
            let data = try await readData(url: url, authorization: authorization)
            guard let page = try? JSONDecoder().decode(GoogleEventsResponse.self, from: data) else {
                throw GoogleCalendarError.malformedResponse
            }
            if explicitCoverage {
                guard page.items != nil else { throw GoogleCalendarError.malformedResponse }
                if let next = page.nextPageToken, !seenPageTokens.insert(next).inserted {
                    throw GoogleCalendarError.malformedResponse
                }
            }
            events += page.items ?? []
            pageToken = page.nextPageToken
            syncToken = page.nextSyncToken ?? syncToken
        } while pageToken != nil
        return (events, syncToken)
    }

    private func readAuthorization(calendar: GoogleCalendar) async throws -> GoogleCalendarReadAuthorization {
        await ensureCloudCalendarAccess(for: [calendar.accountEmail])
        if let context = FeatureAccessStore.shared.calendarReadContext {
            return .cloud(email: calendar.accountEmail, context: context)
        }
        guard accounts.first(where: { $0.id == calendar.accountEmail.lowercased() })?.cloudOnly != true,
              !(try await BananaAccount.requiresCloudCalendar(email: calendar.accountEmail)) else {
            throw CloudCalendarSnapshot.Failure.withoutSession(signedIn: BananaAccount.shared.isSignedIn,
                                                               provingAgain: BananaAccount.shared.isProvingAgain)
        }
        return .direct(try await accessToken(forCalendarID: calendar.id))
    }

    nonisolated private static func readData(url: URL, authorization: GoogleCalendarReadAuthorization) async throws -> Data {
        try Task.checkCancellation()
        let data: Data
        let status: Int
        switch authorization {
        case .cloud(let email, let context):
            (data, status) = try await BananaAccount.shared.calendarRead(url: url, email: email, context: context)
        case .direct(let token):
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let answer = try await URLSession.shared.data(for: request)
            guard let http = answer.1 as? HTTPURLResponse else { throw GoogleCalendarError.malformedResponse }
            data = answer.0; status = http.statusCode
        }
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(GoogleAPIErrorEnvelope.self, from: data))?.error.message
            throw GoogleCalendarError.api(status: status, message: message)
        }
        try Task.checkCancellation()
        return data
    }

    struct SyncOutcome {
        let snapshot: GoogleEventSync.Snapshot
        let changedIDs: Set<String>
        let wasFullRead: Bool
        let hadBaseline: Bool
    }

    private func loadDiskSnapshots(for ids: [String]) async {
        let wanted = ids.filter { eventCache[$0] == nil && !diskCacheChecked.contains($0) }
        guard !wanted.isEmpty else { return }
        diskCacheChecked.formUnion(wanted)
        let loaded = await Task.detached(priority: .userInitiated) {
            wanted.compactMap { id in GoogleEventDiskCache.load(calendarID: id).map { (id, $0) } }
        }.value
        for (id, snapshot) in loaded where eventCache[id] == nil {
            eventCache[id] = snapshot
        }
    }

    private func syncCalendars(_ calendars: [GoogleCalendar],
                               window: (start: Date, end: Date),
                               dirtyCalendarIDs: Set<String> = []) async -> [String: Result<SyncOutcome, Error>] {
        var results: [String: Result<SyncOutcome, Error>] = [:]
        var uniqueByAccount: [String: GoogleCalendar] = [:]
        for calendar in calendars {
            let key = calendar.accountEmail.lowercased()
            if uniqueByAccount[key] == nil {
                uniqueByAccount[key] = calendar
            }
        }
        await ensureCloudCalendarAccess(for: Array(uniqueByAccount.keys))
        let readContext = FeatureAccessStore.shared.calendarReadContext
        var authByAccount: [String: Result<GoogleCalendarReadAuthorization, Error>] = [:]
        await withTaskGroup(of: (String, Result<GoogleCalendarReadAuthorization, Error>).self) { group in
            for (accountKey, sampleCalendar) in uniqueByAccount {
                group.addTask { @MainActor [weak self] in
                    guard let self else {
                        return (accountKey, .failure(GoogleCalendarError.notConnected))
                    }
                    do {
                        return (accountKey, .success(try await self.readAuthorization(calendar: sampleCalendar)))
                    } catch {
                        return (accountKey, .failure(error))
                    }
                }
            }
            for await (accountKey, result) in group {
                authByAccount[accountKey] = result
            }
        }
        var requests: [(id: String, authorization: GoogleCalendarReadAuthorization, previous: GoogleEventSync.Snapshot?, forceRead: Bool)] = []
        for calendar in calendars {
            switch authByAccount[calendar.accountEmail.lowercased()] {
            case .success(let auth):
                requests.append((calendar.id, auth, eventCache[calendar.id], dirtyCalendarIDs.contains(calendar.id)))
            case .failure(let error):
                results[calendar.id] = .failure(error)
            case nil:
                results[calendar.id] = .failure(GoogleCalendarError.notConnected)
            }
        }
        let now = Date()
        let running = requests.map { request in
            (request.id, Task.detached(priority: .userInitiated) { () -> Result<SyncOutcome, Error> in
                do {
                    return .success(try await Self.sync(calendarID: request.id, authorization: request.authorization,
                                                        previous: request.previous, window: window, now: now,
                                                        forceRead: request.forceRead))
                } catch {
                    return .failure(error)
                }
            })
        }
        var trace: [String: String] = [:]
        for (id, task) in running {
            let result = await task.value
            switch result {
            case .success(let outcome):
                trace[id] = "\(outcome.wasFullRead ? "full" : "incremental"), \(outcome.changedIDs.count) changed, token \(outcome.snapshot.syncToken == nil ? "none" : "yes")"
            case .failure(let error):
                trace[id] = "FAILED \(error)"
                if Self.isCalendarGone(error) {
                    Self.log.notice("[google] calendar \(id, privacy: .public) no longer exists — reloading the list")
                    calendarsLoadedAt = nil
                }
                if case GoogleCalendarError.api(status: 401, _) = error, let owner = account(forCalendarID: id) {
                    tokenCache[owner.id] = nil
                }
            }
            results[id] = result
        }
        guard readContext == FeatureAccessStore.shared.calendarReadContext else {
            return Dictionary(uniqueKeysWithValues: calendars.map { ($0.id, .failure(CloudCalendarSnapshot.Failure.contextChanged)) })
        }
        lastSyncTrace = trace
        return results
    }

    nonisolated private static func sync(calendarID: String, authorization: GoogleCalendarReadAuthorization,
                                         previous: GoogleEventSync.Snapshot?,
                                         window: (start: Date, end: Date), now: Date,
                                         forceRead: Bool = false) async throws -> SyncOutcome {
        var refused = false
        switch GoogleEventSync.readPlan(previous, window: window, now: now, forceRead: forceRead) {
        case .reuse:
            if let previous {
                return SyncOutcome(snapshot: previous, changedIDs: [], wasFullRead: false, hadBaseline: true)
            }
        case .incremental(let syncToken) where authorization.accepts(cursor: syncToken):
            if let previous {
                do {
                    let page = try await fetchAllPages(firstPage: incrementalURL(calendarID: calendarID, syncToken: syncToken),
                                                       authorization: authorization)
                    var snapshot = previous
                    snapshot.events = GoogleEventSync.apply(page.events, to: previous.events)
                    snapshot.fetchedAt = now
                    snapshot.syncToken = page.syncToken
                    snapshot.tokenRefusals = nil
                    snapshot.tokenRefusedAt = nil
                    return SyncOutcome(snapshot: snapshot, changedIDs: GoogleEventSync.ids(in: page.events),
                                       wasFullRead: false, hadBaseline: true)
                } catch GoogleCalendarError.api(status: 410, _) {
                    refused = true
                }
            }
        case .incremental, .full:
            break
        }
        let page = try await fetchAllPages(firstPage: syncListURL(calendarID: calendarID, from: window.start, to: window.end),
                                           authorization: authorization)
        let live = page.events.filter { $0.status != "cancelled" }
        let read = GoogleEventSync.Snapshot(start: window.start, end: window.end, fetchedAt: now,
                                            fullReadAt: now, syncToken: page.syncToken, events: live)
        let snapshot = GoogleEventSync.fullRead(read, after: previous, refused: refused, now: now)
        let changed = previous.map { GoogleEventSync.changedIDs(from: $0.events, to: live) } ?? []
        return SyncOutcome(snapshot: snapshot, changedIDs: changed, wasFullRead: true,
                           hadBaseline: previous != nil)
    }

    nonisolated private static func syncListURL(calendarID: String, from start: Date, to end: Date) -> URL {
        var components = URLComponents(url: eventsURL(calendarID: calendarID), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: rfc3339(start)),
            URLQueryItem(name: "timeMax", value: rfc3339(end)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "maxResults", value: "2500"),
        ]
        return components.url!
    }

    nonisolated private static func incrementalURL(calendarID: String, syncToken: String) -> URL {
        var components = URLComponents(url: eventsURL(calendarID: calendarID), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "syncToken", value: syncToken),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "maxResults", value: "2500"),
        ]
        return components.url!
    }

    @discardableResult
    func createEvent(_ input: CalendarEventInput, calendarInfoID: String) async throws -> String {
        await restoreIfNeeded()
        guard isConnected else { throw GoogleCalendarError.notConnected }
        if calendars.isEmpty { try await loadCalendars() }
        guard let rawCalendarID = Self.rawCalendarID(from: calendarInfoID),
              calendars.first(where: { $0.id == rawCalendarID })?.isWritable == true else {
            throw CalendarEventCreationError.calendarUnavailable
        }

        if input.googleMeetRequestID != nil {
            guard calendars.first(where: { $0.id == rawCalendarID })?.supportsGoogleMeet == true else {
                throw GoogleMeetCreation.Failure.unsupported
            }
            guard input.url == nil else { throw GoogleMeetCreation.Failure.conflictingLink }
        }
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CalendarEventCreationError.emptyTitle }
        guard input.end > input.start else { throw CalendarEventCreationError.invalidDuration }

        var body: [String: Any] = [
            "summary": title,
            "start": Self.eventDateJSON(input.start, allDay: input.isAllDay),
            "end": Self.eventDateJSON(input.end, allDay: input.isAllDay),
            "transparency": input.availability == .free ? "transparent" : "opaque"
        ]
        if let location = input.location?.trimmingCharacters(in: .whitespacesAndNewlines),
           !location.isEmpty {
            body["location"] = location
        }
        var description = input.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let url = input.url {
            if !description.isEmpty { description += "\n\n" }
            description += "Video call: \(url.absoluteString)"
        }
        if !description.isEmpty { body["description"] = description }
        if let recurrenceRules = input.recurrenceRules, !recurrenceRules.isEmpty {
            body["recurrence"] = recurrenceRules
        } else if input.recurrence != .never {
            let rule = ["RRULE:FREQ=\(input.recurrence.googleFrequency)"]
            body["recurrence"] = input.recurrenceEnd.map {
                GoogleRecurrenceRule.truncated(
                    rule, before: RecurrenceEndDate.firstExcludedInstant(lastDayIncluded: $0),
                    allDay: input.isAllDay)
            } ?? rule
        }
        let alertMinutes = [input.alertMinutesBefore, input.secondaryAlertMinutesBefore]
            .compactMap { $0 }
            .uniqued()
        if !alertMinutes.isEmpty {
            body["reminders"] = [
                "useDefault": false,
                "overrides": alertMinutes.map { ["method": "popup", "minutes": $0] }
            ]
        }

        let guests = (input.attendees ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("@") }
        if !guests.isEmpty { body["attendees"] = guests.map { ["email": $0] } }

        if let requestID = input.googleMeetRequestID {
            body["conferenceData"] = GoogleMeetCreation.conference(requestID: requestID)
        }
        let operationID = input.assistantOperationID ?? input.googleMeetRequestID ?? input.clientOperationID
        let assistantReceipt = try operationID.map { try AssistantCalendarIdentity.attach(to: &body, operation: $0) }
        let data = try JSONSerialization.data(withJSONObject: body)
        let escaped = Self.pathComponent(rawCalendarID)
        var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/\(escaped)/events")!
        var query: [URLQueryItem] = []
        if !guests.isEmpty { query.append(.init(name: "sendUpdates", value: "all")) }
        if input.googleMeetRequestID != nil { query.append(.init(name: "conferenceDataVersion", value: "1")) }
        components.queryItems = query.isEmpty ? nil : query
        let url = components.url!
        let response: GoogleEvent
        do {
            response = try await request(url: url, method: "POST", body: data)
        } catch let error as GoogleCalendarError {
            guard case .api(status: 409, message: _) = error, let assistantReceipt,
                  let eventID = body["id"] as? String else { throw error }
            let existingURL = URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(escaped)/events/\(Self.pathComponent(eventID))")!
            let existing: GoogleEvent = try await request(url: existingURL)
            guard existing.status != "cancelled", AssistantCalendarIdentity.matches(existing.extendedProperties?.private, receipt: assistantReceipt) else {
                throw GoogleCalendarError.changedElsewhere
            }
            response = existing
        }
        guard let eventID = response.id else { throw GoogleCalendarError.malformedResponse }
        noteOwnWrite(eventID)
        var finalEvent = response
        if input.googleMeetRequestID != nil {
            let eventURL = URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(escaped)/events/\(Self.pathComponent(eventID))")!
            func status(_ event: GoogleEvent) -> GoogleMeetCreation.State {
                let video = event.hangoutLink ?? event.conferenceData?.entryPoints?.first(where: { $0.entryPointType == "video" })?.uri
                return GoogleMeetCreation.state(videoURL: video, statusCode: event.conferenceData?.createRequest?.status?.statusCode)
            }
            try await GoogleMeetCreation.complete(initial: status(response), retryCreation: {
                var patch = URLComponents(url: eventURL, resolvingAgainstBaseURL: false)!
                patch.queryItems = [.init(name: "conferenceDataVersion", value: "1")]
                if !guests.isEmpty { patch.queryItems?.append(.init(name: "sendUpdates", value: "all")) }
                let data = try JSONSerialization.data(withJSONObject: ["conferenceData": GoogleMeetCreation.conference(requestID: UUID())])
                let updated: GoogleEvent = try await self.request(url: patch.url!, method: "PATCH", body: data)
                finalEvent = updated
                return status(updated)
            }, poll: {
                let updated: GoogleEvent = try await self.request(url: eventURL)
                finalEvent = updated
                return status(updated)
            })
        }
        if (finalEvent.recurrence?.isEmpty ?? true), finalEvent.recurringEventId == nil,
           var cached = eventCache[rawCalendarID] {
            cached.events = GoogleEventSync.apply([finalEvent], to: cached.events)
            eventCache[rawCalendarID] = cached
            let saved = cached
            Task.detached(priority: .utility) { GoogleEventDiskCache.save(saved, calendarID: rawCalendarID) }
        }
        invalidateEventCache(calendarID: rawCalendarID)
        lastError = nil
        return Self.eventInfoID(calendarID: rawCalendarID, eventID: eventID)
    }

    func event(for meeting: MeetingInfo) async throws -> GoogleCalendarEvent {
        guard let infoID = meeting.eventID else { throw GoogleCalendarError.eventUnavailable }
        return try await event(infoID: infoID)
    }

    func event(infoID: String) async throws -> GoogleCalendarEvent {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        if ScaleStress.calendarActionsEnabled { throw GoogleCalendarError.eventUnavailable }
        #endif
        await restoreIfNeeded()
        guard isConnected else { throw GoogleCalendarError.notConnected }
        guard let route = Self.rawEventRoute(from: infoID) else {
            throw GoogleCalendarError.eventUnavailable
        }
        if calendars.isEmpty { try await loadCalendars() }
        let raw = try await rawEvent(calendarID: route.calendarID, eventID: route.eventID)
        guard var value = calendarEvent(raw, calendarID: route.calendarID) else {
            throw GoogleCalendarError.eventUnavailable
        }
        if let masterID = raw.recurringEventId {
            let master = try await rawEvent(calendarID: route.calendarID, eventID: masterID)
            value.recurrenceRules = master.recurrence ?? []
            value.seriesEtag = master.etag
        }
        return value
    }

    @discardableResult
    func updateEvent(
        _ event: GoogleCalendarEvent,
        base: GoogleCalendarEvent? = nil,
        earlier: [GoogleCalendarEvent] = [],
        destinationCalendarInfoID: String? = nil,
        scope: GoogleCalendarEventScope = .occurrence,
        recurrence: GoogleRecurrenceChange = .unchanged,
        fieldsChanged: Bool = true,
        guests: GoogleGuestChange = GoogleGuestChange(),
        checkUnchanged: Bool = true
    ) async throws -> GoogleEventEditOutcome {
        await restoreIfNeeded()
        guard isConnected else { throw GoogleCalendarError.notConnected }
        guard guests.isEmpty || event.canEdit else { throw GoogleCalendarError.notYours }
        if calendars.isEmpty { try await loadCalendars() }
        guard event.canEditPersonal,
              let route = Self.rawEventRoute(from: event.id),
              calendars.first(where: { $0.id == route.calendarID })?.isWritable == true,
              let destinationCalendarID = Self.rawCalendarID(
                from: event.canEdit ? (destinationCalendarInfoID ?? event.calendarInfoID) : event.calendarInfoID
              ),
              calendars.first(where: { $0.id == destinationCalendarID })?.isWritable == true else {
            throw CalendarEventCreationError.calendarUnavailable
        }
        if event.canEdit {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw CalendarEventCreationError.emptyTitle }
            guard event.end > event.start else { throw CalendarEventCreationError.invalidDuration }
        }

        let source = try await rawEvent(calendarID: route.calendarID, eventID: route.eventID)
        guard !GoogleEventEditPolicy.isBananaBlock(source.extendedProperties?.private) else {
            throw GoogleCalendarError.notEditable
        }
        let base: GoogleCalendarEvent? = checkUnchanged
            ? base ?? (source.etag != nil && source.etag == event.etag ? calendarEvent(source, calendarID: route.calendarID) : nil)
            : nil
        let notify = event.access == .full && GoogleEventEditPolicy.notifiesGuests(
            organizerIsSelf: event.organizerIsSelf, otherGuestCount: event.otherGuestCount, guests: guests)

        if scope == .thisAndFollowing, guests.isEmpty,
           event.canEdit, source.recurringEventId != nil, recurrence == .unchanged {
            return try await updateFollowing(event, base: base, earlier: earlier, source: source,
                                             calendarID: route.calendarID,
                                             destinationCalendarID: destinationCalendarID,
                                             checkUnchanged: checkUnchanged)
        }

        var outcome = GoogleEventEditOutcome()
        let endsSeries = recurrence == .endAfterOccurrence
        let seriesEnding = { [self] in
            try await endSeries(after: source, calendarID: route.calendarID, isAllDay: event.isAllDay,
                                ifMatch: checkUnchanged ? event.seriesEtag : nil,
                                baseRules: base.flatMap { $0.recurrenceRules.isEmpty ? nil : $0.recurrenceRules },
                                notify: notify)
        }
        if endsSeries, !fieldsChanged, guests.isEmpty {
            outcome = try await seriesEnding()
            lastError = nil
            return outcome
        }

        let changesRepeat: Bool
        switch recurrence {
        case .setRule, .restore: changesRepeat = true
        case .unchanged, .endAfterOccurrence: changesRepeat = false
        }
        let effectiveScope: GoogleCalendarEventScope = changesRepeat || scope == .series ? .series : .occurrence
        let isChangingCalendar = event.canEdit && destinationCalendarID != route.calendarID
        let expected = checkUnchanged ? GoogleEventRebase.expectedVersion(
            patchesSeries: effectiveScope == .series && source.recurringEventId != nil,
            occurrence: event.etag, series: event.seriesEtag) : nil

        typealias Context = (source: GoogleEvent, target: (event: GoogleEvent, id: String))
        let copy = { [self] (source: GoogleEvent) async throws -> GoogleEventRebase.Copy<Context> in
            let target = try await mutationTarget(source: source, calendarID: route.calendarID, scope: effectiveScope)
            guard let fresh = calendarEvent(source, calendarID: route.calendarID) else {
                throw GoogleCalendarError.eventUnavailable
            }
            return .init(fields: fresh.currentFields, version: target.event.etag, context: (source, target))
        }
        let initial: GoogleEventRebase.Copy<Context>? = try await endsSeries ? nil : copy(source)
        var patchedID: String?

        _ = try await GoogleEventRebase.write(
            base: base?.currentFields, mine: event.patchFields, expected: expected,
            earlier: earlier.map(\.patchFields),
            mustSend: recurrence != .unchanged || !guests.isEmpty || isChangingCalendar,
            initial: initial,
            ownChangeFirst: endsSeries ? { outcome = try await seriesEnding() } : nil,
            read: { [self] in try await copy(try await rawEvent(calendarID: route.calendarID, eventID: route.eventID)) },
            send: { [self] fields, current, ifMatch in
                let (source, target) = current.context
                var fields = fields
                if target.id != source.id,
                   let sourceRange = Self.eventRange(source),
                   let targetRange = Self.eventRange(target.event) {
                    let length = fields.end.timeIntervalSince(fields.start)
                    fields.start = targetRange.start.addingTimeInterval(fields.start.timeIntervalSince(sourceRange.start))
                    fields.end = fields.start.addingTimeInterval(length)
                }

                var lines: [String]?
                switch recurrence {
                case .setRule(let rule): lines = EventRepeat.replacingRule(in: target.event.recurrence ?? [], with: rule)
                case .restore(let original): lines = original
                case .unchanged, .endAfterOccurrence: lines = nil
                }
                if lines != nil {
                    guard GoogleEventPatch.canCarryRecurrence(eventID: target.id,
                                                              recurringEventID: target.event.recurringEventId) else {
                        throw GoogleCalendarError.eventUnavailable
                    }
                    outcome.seriesInfoID = Self.eventInfoID(calendarID: route.calendarID, eventID: target.id)
                    outcome.seriesLinesBefore = target.event.recurrence ?? []
                }

                var patch = GoogleEventPatch.body(fields, access: event.access, recurrence: lines,
                                                  isRecurring: event.isRecurring || target.event.recurrence?.isEmpty == false)
                if case .restore(let original) = recurrence, original.isEmpty { patch["recurrence"] = [String]() }
                if !guests.isEmpty {
                    let raw = try await send(url: Self.eventURL(calendarID: route.calendarID, eventID: target.id),
                                             method: "GET", body: nil, account: nil)
                    let current = ((try JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["attendees"] as? [[String: Any]] ?? []
                    if let updated = GoogleGuestPatch.attendees(current, change: guests) { patch["attendees"] = updated }
                }
                let body = try JSONSerialization.data(withJSONObject: patch)
                noteOwnWrite(target.id, source.id)
                let _: GoogleEvent = try await request(
                    url: Self.eventURL(calendarID: route.calendarID, eventID: target.id,
                                       notify: notify && !isChangingCalendar),
                    method: "PATCH", body: body, ifMatch: ifMatch)
                patchedID = target.id
            },
            isStale: GoogleCalendarError.isStale,
            conflict: { GoogleCalendarError.changedElsewhere })

        if isChangingCalendar, let moved = patchedID {
            let _: GoogleEvent = try await request(
                url: Self.moveEventURL(
                    sourceCalendarID: route.calendarID,
                    eventID: moved,
                    destinationCalendarID: destinationCalendarID,
                    notify: notify
                ),
                method: "POST"
            )
        }
        lastError = nil
        return outcome
    }

    private func endSeries(after source: GoogleEvent, calendarID: String, isAllDay: Bool,
                           ifMatch: String?, baseRules: [String]?, notify: Bool) async throws -> GoogleEventEditOutcome {
        guard let sourceID = source.id, let occurrenceStart = Self.eventRange(source)?.start else {
            throw GoogleCalendarError.eventUnavailable
        }
        let masterID = source.recurringEventId ?? sourceID
        let master = masterID == sourceID ? source : try await rawEvent(calendarID: calendarID, eventID: masterID)
        let existing = master.recurrence ?? []
        guard !existing.isEmpty,
              GoogleEventPatch.canCarryRecurrence(eventID: masterID, recurringEventID: master.recurringEventId) else {
            throw GoogleCalendarError.eventUnavailable
        }
        let cut: ([String]) -> [String] = {
            GoogleRecurrenceRule.truncated($0, before: occurrenceStart.addingTimeInterval(1), allDay: isAllDay)
        }
        let url = Self.eventURL(calendarID: calendarID, eventID: masterID, notify: notify)
        let outcome = { (before: [String]) in
            GoogleEventEditOutcome(seriesInfoID: Self.eventInfoID(calendarID: calendarID, eventID: masterID),
                                   seriesLinesBefore: before)
        }
        noteOwnWrite(masterID, sourceID)
        do {
            let _: GoogleEvent = try await request(
                url: url, method: "PATCH", body: try JSONSerialization.data(withJSONObject: ["recurrence": cut(existing)]),
                ifMatch: ifMatch)
            return outcome(existing)
        } catch {
            guard ifMatch != nil, GoogleCalendarError.isStale(error) else { throw error }
        }
        let fresh = try await rawEvent(calendarID: calendarID, eventID: masterID)
        let lines = fresh.recurrence ?? []
        let base = baseRules ?? existing
        switch GoogleEventRebase.endSeries(base: base, current: lines, cut: cut) {
        case .conflict:
            throw GoogleCalendarError.changedElsewhere
        case .alreadyThere:
            return outcome(base)
        case .send(let ended):
            noteOwnWrite(masterID, sourceID)
            do {
                let _: GoogleEvent = try await request(
                    url: url, method: "PATCH", body: try JSONSerialization.data(withJSONObject: ["recurrence": ended]),
                    ifMatch: fresh.etag)
            } catch {
                throw GoogleCalendarError.isStale(error) ? GoogleCalendarError.changedElsewhere : error
            }
            return outcome(lines)
        }
    }

    private func updateFollowing(_ event: GoogleCalendarEvent, base: GoogleCalendarEvent?,
                                 earlier: [GoogleCalendarEvent], source: GoogleEvent, calendarID: String,
                                 destinationCalendarID: String,
                                 checkUnchanged: Bool) async throws -> GoogleEventEditOutcome {
        guard let sourceID = source.id, let masterID = source.recurringEventId,
              let occurrenceStart = Self.eventRange(source)?.start, event.otherGuestCount == 0 else {
            throw GoogleCalendarError.eventUnavailable
        }
        let masterData = try await send(url: Self.eventURL(calendarID: calendarID, eventID: masterID),
                                        method: "GET", body: nil, account: nil)
        guard let masterJSON = try JSONSerialization.jsonObject(with: masterData) as? [String: Any],
              let master = try? JSONDecoder().decode(GoogleEvent.self, from: masterData) else {
            throw GoogleCalendarError.malformedResponse
        }
        let existing = master.recurrence ?? []
        guard !existing.isEmpty, !existing.contains(where: { $0.uppercased().contains("COUNT=") }) else {
            throw GoogleCalendarError.eventUnavailable
        }

        var fields = event.patchFields
        fields.reminders = event.reminders
        if checkUnchanged, let read = event.seriesEtag, let now = master.etag, read != now {
            guard let base, let fresh = calendarEvent(source, calendarID: calendarID),
                  case .merged(var merged, _) = GoogleEventRebase.merge(
                    base: base.currentFields, mine: event.patchFields, theirs: fresh.currentFields,
                    earlier: earlier.map(\.patchFields)) else {
                throw GoogleCalendarError.changedElsewhere
            }
            merged.reminders = merged.reminders ?? fresh.reminders
            fields = merged
        }
        let newBody = GoogleEventPatch.followingSeriesBody(master: masterJSON, fields: fields, rule: existing)
        noteOwnWrite(masterID, sourceID)
        let created: GoogleEvent = try await request(
            url: Self.eventsURL(calendarID: destinationCalendarID), method: "POST",
            body: try JSONSerialization.data(withJSONObject: newBody))
        guard let newID = created.id else { throw GoogleCalendarError.malformedResponse }
        noteOwnWrite(newID)

        let cut = GoogleRecurrenceRule.truncated(existing, before: occurrenceStart, allDay: event.isAllDay)
        do {
            let _: GoogleEvent = try await request(
                url: Self.eventURL(calendarID: calendarID, eventID: masterID, notify: false),
                method: "PATCH", body: try JSONSerialization.data(withJSONObject: ["recurrence": cut]),
                ifMatch: checkUnchanged ? master.etag : nil)
        } catch {
            try? await requestVoid(url: Self.eventURL(calendarID: destinationCalendarID, eventID: newID, notify: false),
                                   method: "DELETE")
            throw error
        }
        lastError = nil
        return GoogleEventEditOutcome(
            newSeriesInfoID: Self.eventInfoID(calendarID: destinationCalendarID, eventID: newID),
            seriesInfoID: Self.eventInfoID(calendarID: calendarID, eventID: masterID),
            seriesLinesBefore: existing)
    }

    func undoFollowing(_ outcome: GoogleEventEditOutcome) async throws {
        guard let newID = outcome.newSeriesInfoID, let newRoute = Self.rawEventRoute(from: newID) else {
            throw GoogleCalendarError.eventUnavailable
        }
        try await restoreRecurrence(outcome)
        noteOwnWrite(newRoute.eventID)
        try await requestVoid(url: Self.eventURL(calendarID: newRoute.calendarID, eventID: newRoute.eventID,
                                                 notify: false),
                              method: "DELETE")
        lastError = nil
    }

    func restoreRecurrence(_ outcome: GoogleEventEditOutcome) async throws {
        guard let seriesID = outcome.seriesInfoID, let route = Self.rawEventRoute(from: seriesID),
              let lines = outcome.seriesLinesBefore, !lines.isEmpty else {
            throw GoogleCalendarError.eventUnavailable
        }
        noteOwnWrite(route.eventID)
        let _: GoogleEvent = try await request(
            url: Self.eventURL(calendarID: route.calendarID, eventID: route.eventID, notify: false),
            method: "PATCH", body: try JSONSerialization.data(withJSONObject: ["recurrence": lines]))
        lastError = nil
    }

    func prepareMove(_ intent: CalendarMoveIntent) async throws -> CalendarMoveIntent.PreparedMove {
        let event = try await event(infoID: intent.eventID)
        guard event.canEdit else { throw GoogleCalendarError.notYours }
        guard let route = Self.rawEventRoute(from: intent.eventID),
              let owner = account(forCalendarID: route.calendarID),
              calendars.first(where: { $0.id == route.calendarID })?.isWritable == true else {
            throw CalendarEventCreationError.calendarUnavailable
        }
        let source = try await rawEvent(calendarID: route.calendarID, eventID: route.eventID)
        guard !GoogleEventEditPolicy.isBananaBlock(source.extendedProperties?.private) else {
            throw GoogleCalendarError.notEditable
        }
        guard source.etag == event.etag else { throw GoogleCalendarError.changedElsewhere }
        if intent.scope == .following, source.recurringEventId != nil {
            return try await prepareFollowingMove(intent, event: event, source: source, calendarID: route.calendarID,
                                                  owner: owner)
        }
        let target = try await mutationTarget(source: source, calendarID: route.calendarID,
                                             scope: intent.scope == .series ? .series : .occurrence)
        guard let range = Self.eventRange(target.event), let etag = target.event.etag,
              !etag.isEmpty else { throw GoogleCalendarError.eventUnavailable }
        let start: Date
        let end: Date
        switch intent.basis(currentStart: event.start) {
        case .conflict:
            throw GoogleCalendarError.changedElsewhere
        case .applied:
            start = range.start
            end = range.end
        case .from(let from):
            start = target.id == route.eventID ? intent.destination
                : range.start.addingTimeInterval(intent.destination.timeIntervalSince(from))
            end = start.addingTimeInterval(event.end.timeIntervalSince(event.start))
        }
        func canonical(_ date: Date) -> Date {
            if range.isAllDay { return GoogleCalendarDates.parseDate(GoogleCalendarDates.dateString(date)) ?? date }
            return GoogleCalendarDates.parseRFC3339(GoogleCalendarDates.rfc3339(date)) ?? date
        }
        return CalendarMoveIntent.PreparedMove(
            accountEmail: owner.email, calendarID: route.calendarID, eventID: target.id,
            expectedETag: etag, destinationStart: canonical(start), destinationEnd: canonical(end),
            isAllDay: range.isAllDay, timeZoneID: event.timeZoneID ?? TimeZone.current.identifier,
            notifyGuests: event.notifiesGuests)
    }

    private func prepareFollowingMove(_ intent: CalendarMoveIntent, event: GoogleCalendarEvent, source: GoogleEvent,
                                      calendarID: String,
                                      owner: GoogleAccountCredential) async throws -> CalendarMoveIntent.PreparedMove {
        guard let masterID = source.recurringEventId, let range = Self.eventRange(source),
              event.otherGuestCount == 0 else {
            throw GoogleCalendarError.eventUnavailable
        }
        if case .conflict = intent.basis(currentStart: event.start) { throw GoogleCalendarError.changedElsewhere }
        let masterData = try await send(url: Self.eventURL(calendarID: calendarID, eventID: masterID),
                                        method: "GET", body: nil, account: owner)
        guard let masterJSON = try JSONSerialization.jsonObject(with: masterData) as? [String: Any],
              let master = try? JSONDecoder().decode(GoogleEvent.self, from: masterData),
              let etag = master.etag, !etag.isEmpty else {
            throw GoogleCalendarError.malformedResponse
        }
        let existing = master.recurrence ?? []
        guard !existing.isEmpty, !existing.contains(where: { $0.uppercased().contains("COUNT=") }) else {
            throw GoogleCalendarError.eventUnavailable
        }
        func canonical(_ date: Date) -> Date {
            if range.isAllDay { return GoogleCalendarDates.parseDate(GoogleCalendarDates.dateString(date)) ?? date }
            return GoogleCalendarDates.parseRFC3339(GoogleCalendarDates.rfc3339(date)) ?? date
        }
        var fields = event.patchFields
        fields.start = canonical(intent.destination)
        fields.end = canonical(intent.destination.addingTimeInterval(event.end.timeIntervalSince(event.start)))
        fields.reminders = event.reminders
        var series = GoogleEventPatch.followingSeriesBody(master: masterJSON, fields: fields, rule: existing)
        series["id"] = intent.followingSeriesID
        let body = try JSONSerialization.data(withJSONObject: series)
        return CalendarMoveIntent.PreparedMove(
            accountEmail: owner.email, calendarID: calendarID, eventID: masterID,
            expectedETag: etag, destinationStart: fields.start, destinationEnd: fields.end,
            isAllDay: range.isAllDay, timeZoneID: event.timeZoneID ?? TimeZone.current.identifier,
            notifyGuests: false,
            following: .init(seriesID: intent.followingSeriesID, series: body, linesBefore: existing,
                             linesAfter: GoogleRecurrenceRule.truncated(existing, before: range.start,
                                                                        allDay: range.isAllDay)))
    }

    private func applyFollowingMove(_ move: CalendarMoveIntent.PreparedMove,
                                    _ following: CalendarMoveIntent.PreparedMove.Following,
                                    owner: GoogleAccountCredential) async throws {
        noteOwnWrite(following.seriesID)
        do {
            let _: GoogleEvent = try await request(url: Self.eventsURL(calendarID: move.calendarID), method: "POST",
                                                   body: following.series, account: owner)
        } catch GoogleCalendarError.api(status: 409, message: _) {
            let made: GoogleEvent = try await request(
                url: Self.eventURL(calendarID: move.calendarID, eventID: following.seriesID), account: owner)
            guard made.status != "cancelled" else { throw GoogleCalendarError.changedElsewhere }
        }
        let ended = try await GoogleEventRebase.once(isStale: GoogleCalendarError.isStale) { () async throws -> Bool in
            let master: GoogleEvent = try await request(
                url: Self.eventURL(calendarID: move.calendarID, eventID: move.eventID), account: owner)
            switch GoogleEventRebase.endSeries(base: following.linesBefore, current: master.recurrence ?? [],
                                               cut: { _ in following.linesAfter }) {
            case .alreadyThere:
                return true
            case .conflict:
                return false
            case .send(let lines):
                noteOwnWrite(move.eventID)
                let _: GoogleEvent = try await request(
                    url: Self.eventURL(calendarID: move.calendarID, eventID: move.eventID, notify: false),
                    method: "PATCH", body: try JSONSerialization.data(withJSONObject: ["recurrence": lines]),
                    account: owner, ifMatch: master.etag)
                return true
            }
        }
        guard ended else {
            try? await requestVoid(url: Self.eventURL(calendarID: move.calendarID, eventID: following.seriesID,
                                                      notify: false),
                                   method: "DELETE", account: owner)
            throw GoogleCalendarError.changedElsewhere
        }
    }

    func applyPreparedMove(_ move: CalendarMoveIntent.PreparedMove) async throws {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        if ScaleStress.calendarActionsEnabled { throw GoogleCalendarError.eventUnavailable }
        #endif
        await restoreIfNeeded()
        if calendars.isEmpty { try await loadCalendars() }
        guard let owner = accounts.first(where: { $0.email.lowercased() == move.accountEmail.lowercased() }),
              calendars.contains(where: { $0.id == move.calendarID && $0.isWritable
                  && $0.accountEmail.lowercased() == move.accountEmail.lowercased() }) else {
            throw CalendarEventCreationError.calendarUnavailable
        }
        if let following = move.following {
            try await applyFollowingMove(move, following, owner: owner)
            invalidateEventCache()
            lastError = nil
            return
        }
        let url = Self.eventURL(calendarID: move.calendarID, eventID: move.eventID,
                                notify: move.notifyGuests)
        let current: GoogleEvent = try await request(
            url: Self.eventURL(calendarID: move.calendarID, eventID: move.eventID), account: owner)
        guard let range = Self.eventRange(current) else { throw GoogleCalendarError.eventUnavailable }
        switch move.reconcile(start: range.start, end: range.end, etag: current.etag) {
        case .alreadyApplied:
            invalidateEventCache()
            lastError = nil
            return
        case .conflict: throw GoogleCalendarError.changedElsewhere
        case .sendIfUnchanged: break
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "start": GoogleEventPatch.dateJSON(move.destinationStart, allDay: move.isAllDay,
                                              timeZoneID: move.timeZoneID),
            "end": GoogleEventPatch.dateJSON(move.destinationEnd, allDay: move.isAllDay,
                                            timeZoneID: move.timeZoneID)
        ])
        noteOwnWrite(move.eventID)
        let saved: GoogleEvent = try await request(url: url, method: "PATCH", body: body,
                                                   account: owner, ifMatch: move.expectedETag)
        guard let confirmed = Self.eventRange(saved),
              move.reconcile(start: confirmed.start, end: confirmed.end, etag: saved.etag) == .alreadyApplied else {
            throw GoogleCalendarError.eventUnavailable
        }
        invalidateEventCache()
        lastError = nil
    }

    func deleteEvent(
        eventInfoID: String,
        scope: GoogleCalendarEventScope = .occurrence
    ) async throws {
        try await GoogleEventRebase.once(isStale: GoogleCalendarError.isStale) {
            try await deleteEventOnce(eventInfoID: eventInfoID, scope: scope)
        }
    }

    private func deleteEventOnce(eventInfoID: String, scope: GoogleCalendarEventScope) async throws {
        await restoreIfNeeded()
        guard isConnected else { throw GoogleCalendarError.notConnected }
        if calendars.isEmpty { try await loadCalendars() }
        guard let route = Self.rawEventRoute(from: eventInfoID),
              calendars.first(where: { $0.id == route.calendarID })?.isWritable == true else {
            throw CalendarEventCreationError.calendarUnavailable
        }
        let source = try await rawEvent(calendarID: route.calendarID, eventID: route.eventID)
        noteOwnWrite(route.eventID, source.recurringEventId)

        if scope == .thisAndFollowing {
            guard let masterID = source.recurringEventId else {
                try await requestVoid(url: Self.eventURL(
                    calendarID: route.calendarID, eventID: route.eventID, sendUpdates: true
                ), method: "DELETE")
                lastError = nil
                return
            }
            guard let cutoff = Self.eventRange(source)?.start else {
                throw GoogleCalendarError.eventUnavailable
            }
            let master = try await rawEvent(calendarID: route.calendarID, eventID: masterID)
            let existing = master.recurrence ?? []
            guard !existing.isEmpty else { throw GoogleCalendarError.eventUnavailable }
            let body = try JSONSerialization.data(withJSONObject: [
                "recurrence": GoogleRecurrenceRule.truncated(existing, before: cutoff,
                                                             allDay: Self.eventRange(source)?.isAllDay == true)
            ])
            let _: GoogleEvent = try await request(
                url: Self.eventURL(calendarID: route.calendarID, eventID: masterID, sendUpdates: true),
                method: "PATCH",
                body: body)
            lastError = nil
            return
        }

        let target = try await mutationTarget(
            source: source,
            calendarID: route.calendarID,
            scope: scope
        )
        noteOwnWrite(target.id)
        try await requestVoid(url: Self.eventURL(
            calendarID: route.calendarID,
            eventID: target.id,
            sendUpdates: true
        ), method: "DELETE")
        lastError = nil
    }

    func setAvailability(of meeting: MeetingInfo, busy: Bool) async throws {
        await restoreIfNeeded()
        guard let infoID = meeting.eventID, let route = Self.rawEventRoute(from: infoID) else {
            throw GoogleCalendarError.eventUnavailable
        }
        let body = try JSONSerialization.data(withJSONObject: ["transparency": busy ? "opaque" : "transparent"])
        noteOwnWrite(route.eventID)
        _ = try await GoogleEventRebase.once(isStale: GoogleCalendarError.isStale) {
            try await send(url: Self.eventURL(calendarID: route.calendarID, eventID: route.eventID),
                           method: "PATCH", body: body, account: nil)
        }
        invalidateEventCache()
        lastError = nil
    }

    func respond(to meeting: MeetingInfo, with response: GoogleCalendarRSVP, accountEmail: String? = nil) async throws {
        guard let infoID = meeting.eventID, let route = Self.rawEventRoute(from: infoID) else {
            throw GoogleCalendarError.eventUnavailable
        }
        try await respondToInvite(calendarID: route.calendarID, eventID: route.eventID, with: response, accountEmail: accountEmail)
    }

    func respondToInvite(calendarID: String, eventID: String, with response: GoogleCalendarRSVP, accountEmail: String? = nil) async throws {
        await restoreIfNeeded()
        let credential = accountEmail.flatMap { email in accounts.first { $0.id == email.lowercased() } }
        let route = (calendarID: calendarID, eventID: eventID)
        let url = Self.eventURL(calendarID: route.calendarID, eventID: route.eventID)
        try await GoogleEventRebase.once(isStale: GoogleCalendarError.isStale) {
            let data = try await send(url: url, method: "GET", body: nil, account: credential)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let attendees = json["attendees"] as? [[String: Any]],
                  let updated = GoogleRSVPPatch.attendees(attendees, replying: response) else {
                throw GoogleCalendarError.api(status: 400, message: "You aren’t a guest on this event, so there is nothing to reply to.")
            }
            let body = try JSONSerialization.data(withJSONObject: ["attendees": updated])
            noteOwnWrite(route.eventID)
            _ = try await send(url: Self.eventURL(calendarID: route.calendarID, eventID: route.eventID,
                                                  sendUpdates: true),
                               method: "PATCH", body: body, account: credential)
        }
        lastError = nil
        invalidateEventCache()
    }

    func importEvent(calendarID: String, body: Data, accountEmail: String) async throws {
        await restoreIfNeeded()
        guard let credential = accounts.first(where: { $0.id == accountEmail.lowercased() }) else {
            throw GoogleCalendarError.notConnected
        }
        let url = Self.eventsURL(calendarID: calendarID).appending(path: "import")
        let imported: GoogleEvent = try await request(url: url, method: "POST", body: body, account: credential)
        noteOwnWrite(imported.id)
        lastError = nil
        invalidateEventCache()
    }

    func answerCopy(calendarID: String, eventID: String, attendee: String, with response: GoogleCalendarRSVP,
                    accountEmail: String) async throws {
        await restoreIfNeeded()
        guard let credential = accounts.first(where: { $0.id == accountEmail.lowercased() }) else {
            throw GoogleCalendarError.notConnected
        }
        try await GoogleEventRebase.once(isStale: GoogleCalendarError.isStale) {
            let data = try await send(url: Self.eventURL(calendarID: calendarID, eventID: eventID), method: "GET",
                                      body: nil, account: credential)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let attendees = json["attendees"] as? [[String: Any]],
                  let updated = GoogleRSVPPatch.attendees(attendees, address: attendee, replying: response) else {
                throw GoogleCalendarError.api(status: 400, message: "You aren\u{2019}t a guest on this event, so there is nothing to reply to.")
            }
            let body = try JSONSerialization.data(withJSONObject: ["attendees": updated])
            noteOwnWrite(eventID)
            _ = try await send(url: Self.eventURL(calendarID: calendarID, eventID: eventID, notify: false),
                               method: "PATCH", body: body, account: credential)
        }
        lastError = nil
        invalidateEventCache()
    }

    func createBusyBlock(calendarID: String, title: String, start: Date, end: Date, isAllDay: Bool = false,
                         appItemID: String, variant: String) async throws -> String {
        try await createBusyBlockWithVersion(calendarID: calendarID, title: title, start: start,
            end: end, isAllDay: isAllDay, appItemID: appItemID, variant: variant).id
    }

    func createBusyBlockWithVersion(calendarID: String, title: String, start: Date, end: Date,
                                    isAllDay: Bool, appItemID: String, variant: String,
                                    sources: [String] = [], writer: String? = nil, inputs: String? = nil) async throws
        -> (id: String, etag: String?) {
        let body = try JSONSerialization.data(withJSONObject: GoogleBusyBlocks.body(
            title: title, start: start, end: end, timeZoneID: TimeZone.current.identifier,
            appItemID: appItemID, variant: variant, isAllDay: isAllDay, sources: sources,
            writer: writer, inputs: inputs))
        let created: GoogleEvent = try await request(
            url: Self.eventsURL(calendarID: calendarID), method: "POST", body: body)
        guard let id = created.id else { throw GoogleCalendarError.eventUnavailable }
        noteOwnWrite(id)
        return (id, created.etag)
    }

    @discardableResult
    func updateBusyBlock(calendarID: String, eventID: String, title: String,
                         start: Date, end: Date, isAllDay: Bool = false,
                         appItemID: String, variant: String, expectedETag: String? = nil,
                         sources: [String] = [], writer: String? = nil, inputs: String? = nil) async throws -> String? {
        let version: String
        if let expectedETag { version = expectedETag }
        else { version = try await busyBlockVersion(calendarID: calendarID, eventID: eventID) }
        let body = try JSONSerialization.data(withJSONObject: GoogleBusyBlocks.body(
            title: title, start: start, end: end, timeZoneID: TimeZone.current.identifier,
            appItemID: appItemID, variant: variant, isAllDay: isAllDay, sources: sources,
            writer: writer, inputs: inputs))
        noteOwnWrite(eventID)
        let updated: GoogleEvent = try await request(
            url: Self.eventURL(calendarID: calendarID, eventID: eventID), method: "PATCH", body: body, ifMatch: version)
        return updated.etag
    }

    private func busyBlockVersion(calendarID: String, eventID: String) async throws -> String {
        let event: GoogleEvent = try await request(url: Self.eventURL(calendarID: calendarID, eventID: eventID))
        #if BANANA_BETA
        let variant = CalendarWriteBackVariant.beta
        #else
        let variant = CalendarWriteBackVariant.production
        #endif
        let properties = event.extendedProperties?.private
        guard variant.owns(markerScheme: properties?[GoogleBusyBlocks.variantKey],
                           appItemID: properties?[GoogleBusyBlocks.itemIDKey]),
              let etag = event.etag, !etag.isEmpty else { throw GoogleCalendarError.eventUnavailable }
        return etag
    }

    func deleteBusyBlock(calendarID: String, eventID: String, expectedETag: String? = nil) async throws {
        noteOwnWrite(eventID)
        do {
            let version: String
            if let expectedETag { version = expectedETag }
            else { version = try await busyBlockVersion(calendarID: calendarID, eventID: eventID) }
            try await requestVoid(
                url: Self.eventURL(calendarID: calendarID, eventID: eventID), method: "DELETE", ifMatch: version)
        } catch GoogleCalendarError.api(status: 404, _), GoogleCalendarError.api(status: 410, _) {
        }
    }

    #if !BANANA_PUBLIC
    static func invitationLookupFailureReason(_ error: Error) -> String {
        switch error as? GoogleCalendarError {
        case .notConnected: return "calendar account disconnected"
        case .permissionMissing: return "calendar permission missing"
        case .malformedResponse: return "malformed response"
        case .api(let status, _): return "HTTP \(status)"
        default:
            if let transport = error as? URLError { return "transport \(transport.code.rawValue)" }
            return "calendar request failed"
        }
    }

    func cachedInvitationEvents(calendarID: String, accountEmail: String, after error: Error) -> [GoogleEvent] {
        let email = accountEmail.lowercased()
        guard MailInviteLookup.calendarIDs(account: email, connected: accounts.map(\.id), calendars: calendars)
            .contains(calendarID) else { return [] }
        if let error = error as? GoogleCalendarError {
            guard case .api(let status, _) = error, (500..<600).contains(status) else { return [] }
        } else if let network = error as? URLError {
            guard [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost].contains(network.code) else { return [] }
        } else { return [] }
        return eventCache[calendarID]?.events ?? []
    }
    #endif

    func events(calendarID: String, iCalUID: String, accountEmail: String? = nil) async throws -> [GoogleEvent] {
        let credential: GoogleAccountCredential?
        if let accountEmail {
            guard let connected = accounts.first(where: { $0.id == accountEmail.lowercased() }) else { throw GoogleCalendarError.notConnected }
            credential = connected
        } else { credential = account(forCalendarID: calendarID) }
        var components = URLComponents(url: Self.eventsURL(calendarID: calendarID), resolvingAgainstBaseURL: false)!
        var events: [GoogleEvent] = [], seen = Set<String>(), token: String?
        repeat {
            try Task.checkCancellation()
            components.queryItems = MailInviteEvent.lookupQueryItems(iCalUID: iCalUID, pageToken: token)
            let page: GoogleEventsResponse = try await request(url: components.url!, account: credential)
            events.append(contentsOf: page.items ?? [])
            token = page.nextPageToken
            if let token, !seen.insert(token).inserted { throw GoogleCalendarError.malformedResponse }
        } while token != nil
        return events
    }

    func tagAsOwnedBusyBlock(calendarID: String, eventID: String,
                             appItemID: String, variant: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "extendedProperties": ["private": [
                GoogleBusyBlocks.itemIDKey: appItemID,
                GoogleBusyBlocks.variantKey: variant,
            ]],
        ])
        noteOwnWrite(eventID)
        let _: GoogleEvent = try await request(
            url: Self.eventURL(calendarID: calendarID, eventID: eventID), method: "PATCH", body: body)
    }

    struct ProbeOccurrence {
        let infoID: String
        let title: String
        let start: Date
    }

    func probeOccurrences(calendarID: String, query: String, from start: Date, to end: Date) async throws -> [ProbeOccurrence] {
        var components = URLComponents(url: Self.eventsURL(calendarID: calendarID), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: Self.rfc3339(start)),
            URLQueryItem(name: "timeMax", value: Self.rfc3339(end)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "250"),
        ]
        let page: GoogleEventsResponse = try await request(url: components.url!)
        return (page.items ?? []).compactMap { event in
            guard event.status != "cancelled", let id = event.id, let range = Self.eventRange(event),
                  (event.summary ?? "").hasPrefix(query) else { return nil }
            return ProbeOccurrence(infoID: Self.eventInfoID(calendarID: calendarID, eventID: id),
                                   title: event.summary ?? "", start: range.start)
        }
    }

    func ownedBusyBlocks(calendarID: String, variant: String,
                         from start: Date, to end: Date, allDates: Bool = false) async throws -> [String: [String]] {
        try await ownedBusyBlockDetails(calendarID: calendarID, variant: variant, from: start, to: end, allDates: allDates)
            .mapValues { $0.map(\.eventID) }
    }

    typealias OwnedBlock = OwnedBusyBlock

    func ownedBusyBlocksInSharedRead(calendarID: String, variant: String,
                                     from start: Date, to end: Date, now: Date = Date()) -> [String: [OwnedBlock]]? {
        guard coreFailures[calendarID] == nil, !coreFreshness.dirtyCalendarIDs.contains(calendarID),
              coreFreshness.coveredCalendarIDs.contains(calendarID),
              let snapshot = eventCache[calendarID] else { return nil }
        return OwnedBusyBlocks.inSharedRead(snapshot, variant: variant, from: start, to: end, now: now)
    }

    func ownedBusyBlockDetails(calendarID: String, variant: String,
                               from start: Date, to end: Date, allDates: Bool = false) async throws -> [String: [OwnedBlock]] {
        var found: [String: [OwnedBlock]] = [:]
        var pageToken: String?
        repeat {
            var components = URLComponents(url: Self.eventsURL(calendarID: calendarID),
                                           resolvingAgainstBaseURL: false)!
            var query = [
                URLQueryItem(name: "timeMin", value: Self.rfc3339(start)),
                URLQueryItem(name: "timeMax", value: Self.rfc3339(end)),
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "maxResults", value: "2500"),
                URLQueryItem(name: "privateExtendedProperty",
                             value: GoogleBusyBlocks.ownershipFilter(variant: variant)),
            ]
            if allDates {
                query.removeAll { ["timeMin", "timeMax", "singleEvents"].contains($0.name) }
                query.append(URLQueryItem(name: "singleEvents", value: "false"))
            }
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            components.queryItems = query
            let page: GoogleEventsResponse = try await request(url: components.url!)
            do {
                try OwnedBusyBlocks.collect(page.items ?? [], variant: variant, into: &found)
            } catch {
                throw GoogleCalendarError.malformedResponse
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return found
    }

    nonisolated private static func eventsURL(calendarID: String) -> URL {
        URL(string: "https://www.googleapis.com/calendar/v3/calendars/\(pathComponent(calendarID))/events")!
    }

    private func performRestore() async {
        defer { restorationFinished = true }
        guard isConfigured else { return }
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return }
        #endif
        heldAccounts = Self.storedAccounts()

        if AppVariant.mayMigrateGoogleSDKSession, accounts.isEmpty, GIDSignIn.sharedInstance.hasPreviousSignIn() {
            do {
                let user: GIDGoogleUser = try await withCheckedThrowingContinuation { continuation in
                    GIDSignIn.sharedInstance.restorePreviousSignIn { user, error in
                        if let error { continuation.resume(throwing: Self.signInFailure(error)) }
                        else if let user { continuation.resume(returning: user) }
                        else { continuation.resume(throwing: GoogleCalendarError.notConnected) }
                    }
                }
                try accept(user)
            } catch {
                GIDSignIn.sharedInstance.signOut()
                return
            }
        }
        guard !accounts.isEmpty else {
            #if !BANANA_PUBLIC
            sweepVoicePurges()
            #endif
            return
        }
        #if !BANANA_PUBLIC
        cancelVoicePurge(accounts: accounts.map(\.email))
        #endif
        if !calendars.isEmpty {
            refreshCalendarsInBackground()
            return
        }
        do {
            try await loadCalendars()
        } catch CloudCalendarSnapshot.Failure.contextChanged {
            do {
                try await loadCalendars()
            } catch is CancellationError {
            } catch {
                lastError = Self.friendlyMessage(for: error)
            }
        } catch is CancellationError {
        } catch {
            lastError = Self.friendlyMessage(for: error)
        }
    }

    private func accept(_ user: GIDGoogleUser) throws {
        let missing = Self.requiredScopes.filter { user.grantedScopes?.contains($0) != true }
        guard missing.isEmpty else { throw GoogleCalendarError.permissionMissing }
        guard let email = user.profile?.email, !email.isEmpty else {
            throw GoogleCalendarError.notConnected
        }
        heldAccounts = GoogleAccountStore.upsert(GoogleAccountCredential(
            email: email,
            refreshToken: user.refreshToken.tokenString,
            grantedScopes: user.grantedScopes ?? []))
        publishAccountHint(email)
        restorationFinished = true
    }

    nonisolated private static func signInFailure(_ error: Error) -> Error {
        if let error = error as? GIDSignInError, error.code == .canceled { return CancellationError() }
        return error
    }

    private func interactiveSignIn(hint: String?, askAgain: Bool = true,
                                   request: GoogleScopes.SignInRequest = .standard) async throws -> GIDSignInResult {
        var hint = hint
        while true {
            let result = try await presentGoogleSignIn(hint: hint, scopes: request.scopes)
            let missing = GoogleScopes.missing(granted: Set(result.user.grantedScopes ?? []))
            guard request == .standard, askAgain, !missing.isEmpty, await GoogleConsentRetry.ask(missing) else { return result }
            hint = result.user.profile?.email ?? hint
        }
    }

    private func presentGoogleSignIn(hint: String?, scopes: [String]) async throws -> GIDSignInResult {
        #if os(iOS)
        guard let presenter = Self.presentingViewController() else {
            throw GoogleCalendarError.noPresentationContext
        }
        return try await withCheckedThrowingContinuation { continuation in
            GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter,
                hint: hint,
                additionalScopes: scopes
            ) { result, error in
                if let error { continuation.resume(throwing: Self.signInFailure(error)) }
                else if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: GoogleCalendarError.notConnected) }
            }
        }
        #elseif os(macOS)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first else {
            throw GoogleCalendarError.noPresentationContext
        }
        return try await withCheckedThrowingContinuation { continuation in
            GIDSignIn.sharedInstance.signIn(
                withPresenting: window,
                hint: hint,
                additionalScopes: scopes
            ) { result, error in
                if let error { continuation.resume(throwing: Self.signInFailure(error)) }
                else if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: GoogleCalendarError.notConnected) }
            }
        }
        #endif
    }

    private func observeAccountHint() {
        #if PI_DEVELOPMENT || BANANA_DEVELOPMENT
        return
        #endif
        applyAccountHint()
        accountHintObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyAccountHint() }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.cloud.synchronize()
            self.applyAccountHint()
        }
    }

    private func applyAccountHint() {
        #if PI_DEVELOPMENT || BANANA_DEVELOPMENT
        return
        #endif
        suggestedAccountEmail = Self.normalizedEmail(cloud.string(forKey: Self.accountHintKey))
    }

    private func publishAccountHint(_ email: String) {
        #if PI_DEVELOPMENT || BANANA_DEVELOPMENT
        return
        #endif
        guard let email = Self.normalizedEmail(email) else { return }
        suggestedAccountEmail = email
        guard cloud.string(forKey: Self.accountHintKey) != email else { return }
        cloud.set(email, forKey: Self.accountHintKey)
        cloud.synchronize()
    }

    private func clearAccountHint() {
        #if PI_DEVELOPMENT || BANANA_DEVELOPMENT
        return
        #endif
        suggestedAccountEmail = nil
        cloud.removeObject(forKey: Self.accountHintKey)
        cloud.synchronize()
    }

    private static func normalizedEmail(_ email: String?) -> String? {
        email?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    #if os(iOS)
    private static func presentingViewController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
        var current = root
        while let presented = current?.presentedViewController, !presented.isBeingDismissed { current = presented }
        if let navigation = current as? UINavigationController { return navigation.visibleViewController }
        if let tabs = current as? UITabBarController { return tabs.selectedViewController }
        return current
    }
    #endif

    private func loadCalendars() async throws {
        if let existing = calendarListTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> { @MainActor [weak self] in
            guard let self else { return }
            try await self.performLoadCalendars()
        }
        calendarListTask = task
        defer { calendarListTask = nil }
        try await task.value
    }

    private func performLoadCalendars() async throws {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return }
        #endif
        guard !accounts.isEmpty else {
            calendars = []
            eventCache = [:]
            Task.detached(priority: .utility) {
                GoogleCalendarListDiskCache.clear()
                GoogleEventDiskCache.prune(keeping: [])
            }
            return
        }
        await ensureCloudCalendarAccess(for: accounts.map(\.id))
        let readContext = FeatureAccessStore.shared.calendarReadContext
        let snapshotAccounts = accounts
        var resultsByAccount: [String: Result<[GoogleCalendar], Error>] = [:]
        await withTaskGroup(of: (String, Result<[GoogleCalendar], Error>).self) { group in
            for account in snapshotAccounts {
                group.addTask { @MainActor [weak self] in
                    guard let self else {
                        return (account.id, .failure(GoogleCalendarError.notConnected))
                    }
                    do {
                        let loaded = try await self.calendars(for: account)
                        return (account.id, .success(loaded))
                    } catch {
                        return (account.id, .failure(error))
                    }
                }
            }
            for await (accountID, result) in group {
                resultsByAccount[accountID] = result
            }
        }
        var merged: [GoogleCalendar] = []
        var failures: [String] = []
        var unreadable: Set<String> = []
        for account in snapshotAccounts {
            switch resultsByAccount[account.id] {
            case .success(let loaded):
                Self.log.notice("[google] \(account.email, privacy: .public): loaded \(loaded.count, privacy: .public) calendar(s)")
                let previously = calendars.filter { $0.accountEmail.lowercased() == account.id }
                if loaded.isEmpty, !previously.isEmpty {
                    let error = GoogleCalendarError.malformedResponse
                    Self.log.error("[google] \(account.email, privacy: .public): calendar load FAILED — \(String(describing: error), privacy: .public)")
                    failures.append("\(account.email): \(Self.friendlyMessage(for: error))")
                    unreadable.insert(account.id)
                    merged += previously
                } else {
                    merged += loaded
                }
            case .failure(let error):
                Self.log.error("[google] \(account.email, privacy: .public): calendar load FAILED — \(String(describing: error), privacy: .public)")
                failures.append("\(account.email): \(Self.friendlyMessage(for: error))")
                unreadable.insert(account.id)
                merged += calendars.filter { $0.accountEmail.lowercased() == account.id }
            case nil:
                unreadable.insert(account.id)
                merged += calendars.filter { $0.accountEmail.lowercased() == account.id }
            }
        }
        guard readContext == FeatureAccessStore.shared.calendarReadContext else {
            throw CloudCalendarSnapshot.Failure.contextChanged
        }
        accountsWithUnreadableCalendars = unreadable
        calendarsLoadedAt = Date()
        merged = GoogleCalendar.onePerCalendar(merged)
        let unowned = merged.filter { $0.accessRole == "owner" && !$0.isOwnedByAccount }.map(\.displayTitle).sorted()
        if unowned != lastUnownedOwnerRoleTitles {
            lastUnownedOwnerRoleTitles = unowned
            if !unowned.isEmpty {
                PlaybackDiagnostics.shared.log("calendars", "owner role but not this account's own (no primary flag, data owner absent or someone else): \(PlaybackDiagnostics.personal(unowned.joined(separator: ", ")))")
            }
        }
        let sorted = merged.sorted(by: GoogleCalendar.displayOrder)
        if sorted != calendars {
            calendars = sorted
        }
        if !sorted.isEmpty {
            let toPersist = sorted
            Task.detached(priority: .utility) { GoogleCalendarListDiskCache.save(toPersist) }
        }
        if !failures.isEmpty, merged.isEmpty {
            lastError = failures.joined(separator: "; ")
        }
        if failures.isEmpty {
            lastError = nil
            let listed = Set(merged.map(\.id))
            for id in eventCache.keys where !listed.contains(id) { eventCache[id] = nil }
            Task.detached(priority: .utility) { GoogleEventDiskCache.prune(keeping: listed) }
        }
    }

    private func calendars(for account: GoogleAccountCredential, explicitCoverage: Bool = false) async throws -> [GoogleCalendar] {
        var seenPageTokens: Set<String> = []
        var pageToken: String?
        var loaded: [GoogleCalendar] = []
        repeat {
            var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList")!
            if let pageToken {
                components.queryItems = [URLQueryItem(name: "pageToken", value: pageToken)]
            }
            let page: GoogleCalendarListResponse = try await request(url: components.url!, account: account)
            if explicitCoverage {
                guard page.items != nil else { throw GoogleCalendarError.malformedResponse }
                if let next = page.nextPageToken, !seenPageTokens.insert(next).inserted {
                    throw GoogleCalendarError.malformedResponse
                }
            }
            loaded += page.items ?? []
            pageToken = page.nextPageToken
        } while pageToken != nil
        return loaded.filter { !$0.isDeleted }.map {
            var tagged = $0
            tagged.accountEmail = account.email
            return tagged
        }
    }

    func disconnect(email: String) async {
        await BananaAccount.shared.googleDisconnected(email: email)
        linkedAccounts.removeAll { $0.id == email.lowercased() }
        heldAccounts = GoogleAccountStore.remove(email: email)
        tokenCache[email.lowercased()] = nil
        calendars.removeAll { $0.accountEmail.lowercased() == email.lowercased() }
        if accounts.isEmpty { clearAccountHint() }
        #if !BANANA_PUBLIC
        scheduleVoicePurge(account: email)
        #endif
        try? await loadCalendars()
    }

    private func rawEvent(calendarID: String, eventID: String) async throws -> GoogleEvent {
        try await request(url: Self.eventURL(calendarID: calendarID, eventID: eventID))
    }

    private func mutationTarget(
        source: GoogleEvent,
        calendarID: String,
        scope: GoogleCalendarEventScope
    ) async throws -> (event: GoogleEvent, id: String) {
        guard let sourceID = source.id else { throw GoogleCalendarError.eventUnavailable }
        guard scope == .series, let masterID = source.recurringEventId else {
            return (source, sourceID)
        }
        return (try await rawEvent(calendarID: calendarID, eventID: masterID), masterID)
    }

    private func calendarEvent(_ raw: GoogleEvent, calendarID: String) -> GoogleCalendarEvent? {
        guard let rawEventID = raw.id,
              let range = Self.eventRange(raw),
              let calendar = calendars.first(where: { $0.id == calendarID }) else { return nil }
        let attendees = (raw.attendees ?? []).compactMap { attendee -> GoogleCalendarAttendee? in
            guard let email = attendee.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !email.isEmpty else { return nil }
            return GoogleCalendarAttendee(
                email: email,
                displayName: attendee.displayName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                responseStatus: attendee.responseStatus,
                isCurrentUser: attendee.selfAttendee == true,
                isOrganizer: attendee.organizer == true
            )
        }
        let reminders: GoogleCalendarReminderSelection
        if raw.reminders?.useDefault == true {
            reminders = .calendarDefault
        } else {
            let minutes = (raw.reminders?.overrides ?? [])
                .filter { $0.method == nil || $0.method == "popup" }
                .compactMap(\.minutes)
                .uniqued()
                .sorted()
            reminders = minutes.isEmpty ? .none : .custom(minutes)
        }
        return GoogleCalendarEvent(
            id: Self.eventInfoID(calendarID: calendarID, eventID: rawEventID),
            calendarInfoID: Self.calendarInfoID(calendarID),
            calendarTitle: calendar.displayTitle,
            calendarColorHex: calendar.backgroundColor,
            access: GoogleEventEditPolicy.access(
                calendarWritable: calendar.isWritable, locked: raw.locked == true,
                organizerIsSelf: GoogleEventEditPolicy.organizerIsSelf(raw.organizer),
                guestsCanModify: raw.guestsCanModify == true,
                eventType: raw.eventType,
                isBananaBlock: GoogleEventEditPolicy.isBananaBlock(raw.extendedProperties?.private)),
            organizerIsSelf: GoogleEventEditPolicy.organizerIsSelf(raw.organizer),
            etag: raw.etag,
            isRecurring: raw.recurringEventId != nil || raw.recurrence?.isEmpty == false,
            htmlLink: raw.htmlLink.flatMap(URL.init(string:)),
            attendees: attendees,
            timeZoneID: raw.start?.timeZone,
            originalReminders: reminders,
            title: raw.summary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Event",
            start: range.start,
            end: range.end,
            isAllDay: range.isAllDay,
            location: raw.location ?? "",
            notes: raw.description ?? "",
            availability: raw.transparency == "transparent" ? .free : .busy,
            reminders: reminders,
            recurrenceRules: raw.recurrence ?? [],
            copyOf: GoogleBusyBlocks.sources(of: raw.extendedProperties)
        )
    }

    private static func eventRange(_ event: GoogleEvent) -> (start: Date, end: Date, isAllDay: Bool)? {
        GoogleCalendarDates.range(of: event)
    }

    private static func eventURL(
        calendarID: String,
        eventID: String,
        sendUpdates: Bool = false
    ) -> URL {
        let calendar = pathComponent(calendarID)
        let event = pathComponent(eventID)
        var components = URLComponents(
            string: "https://www.googleapis.com/calendar/v3/calendars/\(calendar)/events/\(event)"
        )!
        if sendUpdates {
            components.queryItems = [URLQueryItem(name: "sendUpdates", value: "all")]
        }
        return components.url!
    }

    private static func eventURL(calendarID: String, eventID: String, notify: Bool) -> URL {
        var components = URLComponents(url: eventURL(calendarID: calendarID, eventID: eventID),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "sendUpdates", value: notify ? "all" : "none")]
        return components.url!
    }

    private static func moveEventURL(
        sourceCalendarID: String,
        eventID: String,
        destinationCalendarID: String,
        notify: Bool = true
    ) -> URL {
        let calendar = pathComponent(sourceCalendarID)
        let event = pathComponent(eventID)
        var components = URLComponents(
            string: "https://www.googleapis.com/calendar/v3/calendars/\(calendar)/events/\(event)/move"
        )!
        components.queryItems = [
            URLQueryItem(name: "destination", value: destinationCalendarID),
            URLQueryItem(name: "sendUpdates", value: notify ? "all" : "none")
        ]
        return components.url!
    }

    private func token(for url: URL, account: GoogleAccountCredential?) async throws -> String {
        if let account { return try await accessToken(for: account) }
        if let calendarID = GoogleRequestRouting.calendarID(fromRequestURL: url) {
            return try await accessToken(forCalendarID: calendarID)
        }
        guard let only = accounts.first, accounts.count == 1 else {
            throw GoogleCalendarError.notConnected
        }
        return try await accessToken(for: only)
    }

    private func request<Response: Decodable>(
        url: URL,
        method: String = "GET",
        body: Data? = nil,
        account: GoogleAccountCredential? = nil,
        ifMatch: String? = nil
    ) async throws -> Response {
        let data = try await send(url: url, method: method, body: body, account: account, ifMatch: ifMatch)
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw GoogleCalendarError.malformedResponse }
    }

    private func requestVoid(url: URL, method: String,
                             account: GoogleAccountCredential? = nil, ifMatch: String? = nil) async throws {
        _ = try await send(url: url, method: method, body: nil, account: account, ifMatch: ifMatch)
    }

    private func ensureCloudCalendarAccess(for emails: [String]) async {
        guard FeatureAccessStore.shared.calendarReadContext == nil, BananaAccount.shared.isSignedIn else { return }
        for email in Set(emails.map { $0.lowercased() }.filter { !$0.isEmpty }) {
            var onlyThroughService = accounts.first(where: { $0.id == email })?.cloudOnly == true
            if !onlyThroughService {
                onlyThroughService = (try? await BananaAccount.requiresCloudCalendar(email: email)) == true
            }
            if onlyThroughService {
                await BananaAccount.shared.refreshShared()
                return
            }
        }
    }

    private func invalidateCachesAfterMutation(for url: URL) {
        invalidateEventCache(calendarID: GoogleRequestRouting.calendarID(fromRequestURL: url))
        if url.decodedPathWithoutTrailingSlashes.hasSuffix("/move"),
           let destination = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "destination" })?.value {
            invalidateEventCache(calendarID: destination)
        }
    }

    private func send(url: URL, method: String, body: Data?,
                      account: GoogleAccountCredential?, ifMatch: String? = nil) async throws -> Data {
        if let owner = owner(of: url, account: account) {
            await ensureCloudCalendarAccess(for: [owner.id])
        }
        if let context = FeatureAccessStore.shared.calendarReadContext {
            guard let email = owner(of: url, account: account)?.id else { throw GoogleCalendarError.notConnected }
            if method == "GET" {
                return try await Self.readData(url: url, authorization: .cloud(email: email, context: context))
            }
            let (data, status) = try await BananaAccount.shared.calendarOperation(url: url, method: method,
                body: body, ifMatch: ifMatch, email: email, context: context)
            if status == 412 { throw GoogleCalendarError.changedElsewhere }
            guard (200..<300).contains(status) else {
                let message = (try? JSONDecoder().decode(GoogleAPIErrorEnvelope.self, from: data))?.error.message
                throw GoogleCalendarError.api(status: status, message: message)
            }
            invalidateCachesAfterMutation(for: url)
            return data
        }
        if let owner = owner(of: url, account: account) {
            let refusal = CloudCalendarSnapshot.Failure.withoutSession(signedIn: BananaAccount.shared.isSignedIn,
                                                                        provingAgain: BananaAccount.shared.isProvingAgain)
            if owner.cloudOnly == true { throw refusal }
            if try await BananaAccount.requiresCloudCalendar(email: owner.id) { throw refusal }
        }
        var attempt = 0
        while true {
            attempt += 1
            let token = try await token(for: url, account: account)
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            if let ifMatch { request.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GoogleCalendarError.malformedResponse }
            if http.statusCode == 401, attempt == 1 {
                dropCachedToken(for: url, account: account)
                continue
            }
            if http.statusCode == 412 { throw GoogleCalendarError.changedElsewhere }
            guard (200..<300).contains(http.statusCode) else {
                let message = (try? JSONDecoder().decode(GoogleAPIErrorEnvelope.self, from: data))?.error.message
                throw GoogleCalendarError.api(status: http.statusCode, message: message)
            }
            if method != "GET" { invalidateCachesAfterMutation(for: url) }
            return data
        }
    }

    private func owner(of url: URL, account: GoogleAccountCredential?) -> GoogleAccountCredential? {
        if let account { return account }
        if let calendarID = GoogleRequestRouting.calendarID(fromRequestURL: url) {
            return self.account(forCalendarID: calendarID)
        }
        return accounts.count == 1 ? accounts.first : nil
    }

    private func dropCachedToken(for url: URL, account: GoogleAccountCredential?) {
        if let account {
            tokenCache[account.id] = nil
        } else if let calendarID = GoogleRequestRouting.calendarID(fromRequestURL: url),
                  let owner = self.account(forCalendarID: calendarID) {
            tokenCache[owner.id] = nil
        } else if accounts.count == 1, let only = accounts.first {
            tokenCache[only.id] = nil
        }
    }

    private func accessToken(forCalendarID calendarID: String) async throws -> String {
        guard let account = account(forCalendarID: calendarID) else {
            throw GoogleCalendarError.notConnected
        }
        return try await accessToken(for: account)
    }

    private func accessToken(for account: GoogleAccountCredential) async throws -> String {
        if let cached = tokenCache[account.id], cached.expiresAt > Date() {
            return cached.accessToken
        }
        guard let clientID else {
            Self.log.error("[google] no GIDClientID in this build; cannot mint a token")
            throw GoogleCalendarError.notConnected
        }
        guard !account.refreshToken.isEmpty else {
            Self.log.error("[google] \(account.email, privacy: .public): stored credential has NO refresh token")
            throw GoogleCalendarError.notConnected
        }
        do {
            let minted = try await GoogleTokenMinter.mint(
                refreshToken: account.refreshToken, clientID: clientID)
            Self.log.notice("[google] \(account.email, privacy: .public): minted an access token")
            accountsNeedingReconnect.remove(account.id)
            tokenCache[account.id] = minted
            return minted.accessToken
        } catch GoogleTokenMinter.MintError.credentialRejected(let reason) {
            Self.log.error("[google] \(account.email, privacy: .public): Google REJECTED the refresh token — \(reason ?? "no reason given", privacy: .public)")
            reconnectReasons[account.id] = reason
            accountsNeedingReconnect.insert(account.id)
            tokenCache[account.id] = nil
            lastError = GoogleTokenMinter.reconnectGuidance(for: reason)
            throw GoogleCalendarError.notConnected
        }
    }

    static func isGoogleCalendarInfoID(_ id: String?) -> Bool {
        GoogleCalendarIDs.isCalendarInfoID(id)
    }

    static func isGoogleEventInfoID(_ id: String?) -> Bool {
        GoogleCalendarIDs.isEventInfoID(id)
    }

    @discardableResult
    static func handleOpenURL(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    static func calendarInfoID(_ rawID: String) -> String {
        GoogleCalendarIDs.calendarInfoID(rawID)
    }

    static func rawCalendarID(from infoID: String) -> String? {
        GoogleCalendarIDs.rawCalendarID(from: infoID)
    }

    private static func eventInfoID(calendarID: String, eventID: String) -> String {
        GoogleCalendarIDs.eventInfoID(calendarID: calendarID, eventID: eventID)
    }

    private static func rawEventRoute(from infoID: String) -> (calendarID: String, eventID: String)? {
        GoogleCalendarIDs.rawEventRoute(from: infoID)
    }

    private func calendarInfo(for calendar: GoogleCalendar) -> CalendarSourceInfo {
        CalendarSourceInfo(
            id: Self.calendarInfoID(calendar.id),
            title: calendar.displayTitle,
            colorHex: calendar.backgroundColor,
            sourceID: "google-account:\(calendar.accountEmail.isEmpty ? "connected" : calendar.accountEmail)",
            sourceTitle: calendar.accountEmail.isEmpty ? "Google" : "Google · \(calendar.accountEmail)",
            isDefault: calendar.isPrimary,
            provider: .google,
            supportsGoogleMeet: calendar.supportsGoogleMeet
        )
    }

    private static func calendarInfoSort(
        _ lhs: CalendarSourceInfo,
        _ rhs: CalendarSourceInfo
    ) -> Bool {
        if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }

    nonisolated private static func pathComponent(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "-._~")
        )) ?? raw
    }

    nonisolated private static func rfc3339(_ date: Date) -> String {
        GoogleCalendarDates.rfc3339(date)
    }

    private static func eventDateJSON(
        _ date: Date,
        allDay: Bool,
        timeZoneID: String? = TimeZone.current.identifier
    ) -> [String: String] {
        if allDay { return ["date": GoogleCalendarDates.dateString(date)] }
        var value = ["dateTime": rfc3339(date)]
        if let timeZoneID { value["timeZone"] = timeZoneID }
        return value
    }

    private static func friendlyMessage(for error: Error) -> String {
        if let error = error as? LocalizedError, let message = error.errorDescription {
            return message
        }
        return error.localizedDescription
    }
}

struct CalendarWatchUnsupported: Error {}

private extension CalendarItemRecurrence {
    var googleFrequency: String {
        switch self {
        case .never: return ""
        case .daily: return "DAILY"
        case .weekly: return "WEEKLY"
        case .monthly: return "MONTHLY"
        case .yearly: return "YEARLY"
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}

extension MeetingInfo {
    static func merging(primary: [MeetingInfo], additional: [MeetingInfo]) -> [MeetingInfo] {
        var seen = Set(primary.map(mergeIdentity))
        var result = primary
        for meeting in additional where seen.insert(mergeIdentity(meeting)).inserted {
            result.append(meeting)
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func mergeIdentity(_ meeting: MeetingInfo) -> String {
        let title = meeting.title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return "\(Int(meeting.start.timeIntervalSince1970))-\(Int((meeting.end ?? meeting.start).timeIntervalSince1970))-\(title)"
    }
}

#if BANANA_UNRELEASED
extension GoogleCalendarService {
    func googleConsent(hint: String) async throws -> GoogleConsentResult {
        guard clientID != nil else { throw GoogleConsentError.notConfigured }
        do {
            let result = try await interactiveSignIn(hint: hint)
            defer { GIDSignIn.sharedInstance.signOut() }
            guard let email = result.user.profile?.email else { throw GoogleConsentError.failed }
            if (try? accept(result.user)) != nil {
                accountsNeedingReconnect.remove(email.lowercased())
                reconnectReasons[email.lowercased()] = nil
                tokenCache[email.lowercased()] = nil
                Task { try? await self.loadCalendars() }
            }
            return GoogleConsentResult(email: email,
                refreshToken: result.user.refreshToken.tokenString,
                grantedScopes: result.user.grantedScopes ?? [], serverAuthCode: result.serverAuthCode)
        } catch is CancellationError { throw GoogleConsentError.cancelled }
        catch GoogleCalendarError.noPresentationContext { throw GoogleConsentError.noWindow }
        catch { throw GoogleConsentError.failed }
    }
}

#endif

extension GoogleCalendarService {
    struct SearchPage {
        var events: [GoogleCalendarEvent]
        var calendarTitle: String?
        var next: CalendarSearchCursor?
    }

    func search(_ query: CalendarSearchQuery, after cursor: CalendarSearchCursor? = nil) async throws -> SearchPage {
        guard query.isValid else { return SearchPage(events: [], calendarTitle: nil, next: nil) }
        await restoreIfNeeded()
        await loadCalendarsIfStale()
        try Task.checkCancellation()
        guard isConnected, !hasDegradedSources else { throw GoogleCalendarError.eventUnavailable }
        let ids = calendars.filter { calendar in
            !calendar.isDeleted && !calendar.isHidden && !query.excludedCalendarIDs.contains(Self.calendarInfoID(calendar.id))
                && query.filter.terms.filter { $0.field == "calendar" }.allSatisfy { term in term.op == "not" ? calendar.id != term.value : calendar.id == term.value }
        }.map(\.id).sorted()
        if let cursor {
            guard cursor.query == query, cursor.calendarIDs == ids,
                  ids.indices.contains(cursor.calendarIndex) else { throw GoogleCalendarError.eventUnavailable }
        }
        let index = cursor?.calendarIndex ?? 0
        guard ids.indices.contains(index) else { return SearchPage(events: [], calendarTitle: nil, next: nil) }
        let id = ids[index]
        guard let url = query.googleURL(calendarID: id, pageToken: cursor?.pageToken) else {
            throw GoogleCalendarError.malformedResponse
        }
        let data = try await send(url: url, method: "GET", body: nil, account: nil)
        let page = try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(GoogleEventsResponse.self, from: data)
        }.value
        try Task.checkCancellation()
        guard (page.items?.count ?? 0) <= 50,
              page.nextPageToken == nil || (page.nextPageToken != cursor?.pageToken && page.nextPageToken != "") else {
            throw GoogleCalendarError.malformedResponse
        }
        let next: CalendarSearchCursor?
        if let token = page.nextPageToken {
            next = CalendarSearchCursor(query: query, calendarIDs: ids, calendarIndex: index, pageToken: token)
        } else if index + 1 < ids.count {
            next = CalendarSearchCursor(query: query, calendarIDs: ids, calendarIndex: index + 1, pageToken: nil)
        } else { next = nil }
        let visibleSources = Set((page.items ?? []).compactMap { event -> String? in
            guard let eventID = event.id, GoogleBusyBlocks.sources(of: event.extendedProperties).isEmpty else { return nil }
            return GoogleBusyBlocks.sourceKey(calendarID: id, eventID: eventID)
        })
        return SearchPage(events: (page.items ?? []).filter { event in
            guard event.status != "cancelled" else { return false }
            let sources = GoogleBusyBlocks.sources(of: event.extendedProperties)
            guard sources.isDisjoint(with: visibleSources), !containsCachedSource(in: sources) else { return false }
            return query.filter.terms.allSatisfy { term in
                switch term.field {
                case "text": return ([event.summary, event.location, event.description].compactMap { $0 }.joined(separator: "\n") as NSString).localizedCaseInsensitiveContains(term.value)
                case "status":
                    let status = event.attendees?.first { $0.selfAttendee == true }?.responseStatus ?? "accepted"
                    return term.op == "not" ? status != term.value : status == term.value
                case "allDay": return (event.start?.date != nil) == (term.value == "true")
                case "kind": return event.attendees?.contains { $0.selfAttendee != true } == true
                case "person": return event.attendees?.contains { (($0.displayName ?? "") as NSString).localizedCaseInsensitiveContains(term.value) || (($0.email ?? "") as NSString).localizedCaseInsensitiveContains(term.value) } == true
                default: return true
                }
            }
        }.compactMap {
            calendarEvent($0, calendarID: id)
        }, calendarTitle: calendars.first { $0.id == id }?.displayTitle, next: next)
    }
}

#if DEBUG
extension GoogleCalendarService {
    func injectStoreCaptureCalendars() {
        let sample: [(account: String, calendars: [(String, String)])] = [
            ("me@plan.test", [("Work", "#1A73E8"), ("Personal", "#33B679")]),
            ("me@work.test", [("Team", "#8E24AA")]),
            ("me@home.test", [("Family", "#F4511E")]),
        ]
        var next: [GoogleCalendar] = []
        for entry in sample {
            for (name, color) in entry.calendars {
                let json = #"{"id":"\#(entry.account)/\#(name)","summary":"\#(name)","backgroundColor":"\#(color)","accessRole":"owner","primary":\#(name == "Work" || entry.calendars.count == 1)}"#
                guard var calendar = try? JSONDecoder().decode(GoogleCalendar.self, from: Data(json.utf8)) else { continue }
                calendar.accountEmail = entry.account
                next.append(calendar)
            }
        }
        heldAccounts = sample.map { GoogleAccountCredential(email: $0.account, refreshToken: "", grantedScopes: []) }
        calendars = next
    }
}
#endif

extension GoogleCalendarService {
    nonisolated static func pendingResult(of error: Error, goneMeansDone: Bool = false) -> PendingChangeResult {
        CalendarWriteOutcome.result(of: error, goneMeansDone: goneMeansDone)
    }
}
