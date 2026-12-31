import Combine
import Foundation
import os
#if os(iOS)
import UIKit
#endif

@MainActor
final class CalendarWriteBack: ObservableObject {
    static let shared = CalendarWriteBack()

    @Published private(set) var cleanupRunning = false
    @Published private(set) var cleanupRemovedCount = 0
    @Published private(set) var cleanupPending = UserDefaults.standard.bool(forKey: "banana.busyCleanupPending")

    @Published var enabled = false {
        didSet { defaults.set(enabled, forKey: DefaultsKey.enabled) }
    }
    @Published var goLive = false {
        didSet { defaults.set(goLive, forKey: DefaultsKey.goLive) }
    }
    @Published var liveCalendarID: String? {
        didSet {
            if let liveCalendarID {
                defaults.set(liveCalendarID, forKey: DefaultsKey.calendarID)
            } else {
                defaults.removeObject(forKey: DefaultsKey.calendarID)
            }
        }
    }
    @Published private(set) var calendarAuthorized = false
    @Published private(set) var writableCalendars: [WritableCalendar] = []
    #if DEBUG
    private var usesInjectedPreviewCalendars = false
    func injectPreviewCalendars(_ calendars: [WritableCalendar]) {
        usesInjectedPreviewCalendars = true
        writableCalendars = calendars
    }
    #endif
    private var reserveTaskTime = true
    @Published private(set) var lastError: String?
    @Published private(set) var unsettledError: String?
    @Published private(set) var settledAt = Date()
    @Published private(set) var lastSyncDate: Date?

    @Published private(set) var heldRemovalCount = 0
    @Published private(set) var removingCount = 0
    @Published private(set) var rebuilding = false
    @Published private(set) var adoption: AdoptionState = .notStarted

    private var approveHeldRemovalsOnNextPass = false
    private var refusals = BusyCopyRefusals()
    private(set) var ownedReads = OwnedReadCount()
    private var readMemory: OwnedBlockReadMemory {
        get {
            defaults.data(forKey: DefaultsKey.readMemory)
                .flatMap { try? JSONDecoder().decode(OwnedBlockReadMemory.self, from: $0) } ?? OwnedBlockReadMemory()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: DefaultsKey.readMemory) }
    }
    private var passInFlight = false
    private var passRequestedWhileBusy = false
    private var coalescedRestartStreak = 0
    private var coalescedRestartTask: Task<Void, Never>?
    private var removalGate: BlockRemovalGate {
        didSet {
            if let data = try? JSONEncoder().encode(removalGate) {
                defaults.set(data, forKey: DefaultsKey.removalGate)
            }
        }
    }

    private var sweepRemovalGate: BlockRemovalGate {
        didSet {
            if let data = try? JSONEncoder().encode(sweepRemovalGate) {
                defaults.set(data, forKey: DefaultsKey.sweepRemovalGate)
            }
        }
    }

    private let defaults = UserDefaults.standard
    private nonisolated static let log = Logger(subsystem: "com.boris.banana", category: "calendarWriteBack")
    private var ledger: [AppItemID: LedgerEntry] = [:] { didSet { ledgerDirty = true } }
    private var ledgerDirty = false
    private var ledgerSaveIsUnsafe = false
    private var hasWriteBackPreference = false
    @Published private(set) var questionAnswered = false

    struct WritableCalendar: Identifiable, Hashable {
        let id: String
        let title: String
        let sourceTitle: String
        var provider: CalendarSourceInfo.Provider = .google
        var isOwner = true

        var displayName: String {
            sourceTitle.isEmpty ? title : "\(title) — \(sourceTitle)"
        }
    }

    enum AdoptionState: Equatable {
        case notStarted
        case awaitingConfirmation(LegacyAdoptionReport)
        case running(done: Int, total: Int)
        case finished(LegacyAdoptionReport)
        case skipped
    }

    private struct CalendarIdentity: Codable, Hashable {
        let sourceTitle: String
        let calendarTitle: String
    }

    private(set) var lastSelfCommit: Date?

    struct LedgerEntry: Codable {
        var appItemID: AppItemID
        var eventIdentifier: String
        var calendarID: String
        var writtenHash: Int
        var writtenETag: String? = nil
    }

    private static let variant = CalendarWriteBackVariant.current
    private static var scheme: String { variant.markerScheme }

    private var writerID: String {
        if let id = defaults.string(forKey: DefaultsKey.writerID), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: DefaultsKey.writerID)
        return id
    }
    private static let coverageTolerance: TimeInterval = 60

    private enum DefaultsKey {
        static let enabled = "calendarWriteBack.enabled"
        static let writerID = "calendarWriteBack.writerID"
        static let goLive = "calendarWriteBack.goLive"
        static let calendarID = "calendarWriteBack.calendarID"
        static let userConfigured = "calendarWriteBack.userConfigured"
        static let questionAnswered = "calendarWriteBack.questionAnswered"
        static let excludedCalendarIdentities = "calendarWriteBack.excludedCalendarIdentities"
        static let removalGate = "calendarWriteBack.removalGate.v1"
        static let readMemory = "calendarWriteBack.ownedReadMemory.v1"
        static let sweepRemovalGate = "calendarWriteBack.sweepRemovalGate.v1"
        static let lastSweep = "calendarWriteBack.lastSweep.v1"
        static let lastVariantSweep = "calendarWriteBack.lastVariantSweep.v1"
        static let settledAt = "calendarWriteBack.settledAt.v1"
        static let adoption = "calendarWriteBack.legacyAdoption.v1"
        static let adoptionCalendars = "calendarWriteBack.legacyAdoption.calendars.v1"
        static let adoptionConfirmed = "calendarWriteBack.legacyAdoption.confirmed.v1"
    }

    init() {
        let storedCalendarID = defaults.string(forKey: DefaultsKey.calendarID)
        hasWriteBackPreference = defaults.bool(forKey: DefaultsKey.userConfigured)
            || storedCalendarID != nil
        questionAnswered = defaults.bool(forKey: DefaultsKey.questionAnswered)
        enabled = defaults.bool(forKey: DefaultsKey.enabled)
        goLive = defaults.bool(forKey: DefaultsKey.goLive)
        liveCalendarID = storedCalendarID
        removalGate = defaults.data(forKey: DefaultsKey.removalGate)
            .flatMap { try? JSONDecoder().decode(BlockRemovalGate.self, from: $0) } ?? BlockRemovalGate()
        sweepRemovalGate = defaults.data(forKey: DefaultsKey.sweepRemovalGate)
            .flatMap { try? JSONDecoder().decode(BlockRemovalGate.self, from: $0) } ?? BlockRemovalGate()
        if let stored = defaults.object(forKey: DefaultsKey.settledAt) as? Date { settledAt = stored } else { settled() }
        loadLedger()
        adoption = loadAdoptionState()
        refreshCalendars(enableDefaultIfNeeded: false)
        Task { @MainActor [weak self] in
            self?.enableDefaultWriteBackIfNeeded()
        }
        if ProcessInfo.processInfo.arguments.contains("--approve-held-removals") {
            approveHeldRemovalsOnNextPass = true
        }
    }

    var selectedCalendar: WritableCalendar? {
        guard let liveCalendarID else { return nil }
        return writableCalendars.first { $0.id == liveCalendarID }
    }

    private func settled() {
        settledAt = Date()
        defaults.set(settledAt, forKey: DefaultsKey.settledAt)
    }

    private func report(_ action: String, _ error: Error) {
        guard let message = BusyCopyProblem.message(action, error) else { return }
        if BusyCopyProblem.settlesItself(error) { unsettledError = message } else { lastError = message }
    }

    func refreshCalendars(enableDefaultIfNeeded: Bool = true) {
        #if DEBUG && PI_DEVELOPMENT && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--device-design-review"),
           ProcessInfo.processInfo.arguments.contains("--sample-task-calendars") {
            calendarAuthorized = true
            writableCalendars = [
                WritableCalendar(id: "studio", title: "Planning and operations", sourceTitle: "noor@studio.example"),
                WritableCalendar(id: "research", title: "Planning and operations", sourceTitle: "noor@research.example"),
                WritableCalendar(id: "regional", title: "Planning and operations for regional projects", sourceTitle: "noor@studio.example")
            ]
            return
        }
        #endif
        #if DEBUG
        if BusyCopyNotice.sample != nil {
            calendarAuthorized = true
            writableCalendars = [
                WritableCalendar(id: "main", title: "Noor Haddad", sourceTitle: "noor@plan.example"),
                WritableCalendar(id: "family", title: "Family", sourceTitle: "noor@plan.example", isOwner: false)
            ]
            return
        }
        #endif
        let google = GoogleCalendarService.shared
        calendarAuthorized = google.isConnected
        guard calendarAuthorized else {
            writableCalendars = []
            return
        }
        let infos = Dictionary(google.allCalendarInfos.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        let candidates = google.writeBackCandidates
        writableCalendars = candidates.map {
            WritableCalendar(
                id: $0.infoID,
                title: infos[$0.infoID]?.title ?? $0.titles.first ?? "Calendar",
                sourceTitle: infos[$0.infoID]?.sourceTitle ?? "Google · \($0.accountEmail)",
                provider: .google,
                isOwner: $0.isOwner)
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        if let current = liveCalendarID, !GoogleCalendarIDs.isCalendarInfoID(current) {
            liveCalendarID = nil
        }
        if enableDefaultIfNeeded {
            enableDefaultWriteBackIfNeeded()
        }
        if enabled, selectedCalendar == nil,
           let fallback = writableCalendars.first(where: { $0.isOwner && isPrimary($0.id) })
            ?? writableCalendars.first(where: \.isOwner) {
            liveCalendarID = fallback.id
            goLive = true
        }
    }

    private func isPrimary(_ infoID: String) -> Bool {
        GoogleCalendarService.shared.allCalendarInfos.first { $0.id == infoID }?.isDefault == true
    }

    func requestCalendarAccess() async {
        if !GoogleCalendarService.shared.isConnected {
            await GoogleCalendarService.shared.connect()
        }
        refreshCalendars()
    }

    func selectLiveCalendar(_ id: String?) {
        recordUserPreference()
        liveCalendarID = id
        goLive = true
        lastError = nil
        SmartScheduleStore.shared.settings.writeBackCalendarID = id.flatMap(Self.syncableCalendarID)
    }

    private var syncedObserver: AnyCancellable?

    func bindToSyncedSettings(_ smart: SmartScheduleStore) {
        if smart.settings.writeBackEnabled == nil, enabled {
            smart.settings.writeBackEnabled = true
            smart.settings.writeBackCalendarID = liveCalendarID.flatMap(Self.syncableCalendarID)
        }
        syncedObserver = smart.$settings
            .map { WriteBackChoice(enabled: $0.writeBackEnabled, calendarID: $0.writeBackCalendarID) }
            .removeDuplicates()
            .sink { [weak self] in self?.adopt($0) }
    }

    private static func syncableCalendarID(_ id: String) -> String? {
        GoogleCalendarIDs.isCalendarInfoID(id) ? id : nil
    }

    private struct WriteBackChoice: Equatable {
        var enabled: Bool?
        var calendarID: String?
    }

    private func adopt(_ choice: WriteBackChoice) {
        if let calendarID = choice.calendarID.flatMap(Self.syncableCalendarID), calendarID != liveCalendarID {
            liveCalendarID = calendarID
            goLive = true
        }
        guard let wanted = choice.enabled else { return }
        recordUserPreference()
        if wanted && (cleanupPending || cleanupRunning) { return }
        if wanted { goLive = true }
        if wanted != enabled {
            enabled = wanted
            if wanted {
                lastError = nil
            } else {
                markCleanupPending()
                Task { await retryCleanup() }
            }
        }
    }

    @discardableResult
    func setEnabled(_ newValue: Bool) -> Bool {
        recordUserPreference()
        if !newValue {
            enabled = false
            lastError = nil
            SmartScheduleStore.shared.settings.writeBackEnabled = false
            markCleanupPending()
            Task { await retryCleanup() }
            return true
        }
        guard !cleanupPending && !cleanupRunning else {
            lastError = "Finish removing Banana’s old busy copies before enabling copying again."
            return false
        }
        refreshCalendars()
        guard calendarAuthorized else {
            lastError = "Connect a Google account before enabling write-back."
            enabled = false
            return false
        }
        guard !writableCalendars.isEmpty else {
            lastError = "No writable Google calendars are available."
            enabled = false
            return false
        }
        if selectedCalendar == nil {
            liveCalendarID = writableCalendars.first(where: { isPrimary($0.id) })?.id
                ?? writableCalendars.first?.id
        }
        goLive = true
        enabled = true
        SmartScheduleStore.shared.settings.startCopyingBusyTime()
        SmartScheduleStore.shared.settings.writeBackCalendarID = liveCalendarID.flatMap(Self.syncableCalendarID)
        return true
    }

    @discardableResult
    func purgeMarkedBlocks() async -> Int {
        guard adoptionPermitsWriting else {
            lastError = "Busy blocks can’t be rebuilt until older blocks have been taken over (or skipped) — nothing would write them back."
            return 0
        }
        guard !rebuilding else { return 0 }
        rebuilding = true
        defer { rebuilding = false }
        while passInFlight {
            guard !Task.isCancelled else { return 0 }
            try? await Task.sleep(for: .milliseconds(250))
        }
        passInFlight = true
        defer { passInFlight = false }
        lastError = nil
        let removed = await removeEveryOwnedBlock(reason: "rebuild")
        ledger = ledger.filter { !GoogleCalendarIDs.isCalendarInfoID($0.value.calendarID) }
        removalGate = BlockRemovalGate()
        defaults.removeObject(forKey: DefaultsKey.readMemory)
        heldRemovalCount = 0
        saveLedger()
        return removed
    }

    func approveHeldRemovals() {
        approveHeldRemovalsOnNextPass = true
        heldRemovalCount = 0
    }

    private func markCleanupPending() {
        cleanupPending = true
        UserDefaults.standard.set(true, forKey: "banana.busyCleanupPending")
    }

    func retryCleanup() async {
        guard !enabled, !cleanupRunning else { return }
        markCleanupPending()
        guard !passInFlight else {
            lastError = "A calendar update is finishing. Retry cleanup in a moment."
            return
        }
        guard GoogleCalendarService.shared.isConnected else {
            lastError = "Reconnect the affected Google accounts, then retry cleanup. Busy copying stays off."
            return
        }
        cleanupRunning = true
        passInFlight = true
        defer { cleanupRunning = false; passInFlight = false }
        lastError = nil
        await GoogleCalendarService.shared.refresh()
        if GoogleCalendarService.shared.hasDegradedSources {
            lastError = "Some calendars could not be read. Reconnect the affected accounts and retry cleanup."
            return
        }
        if let error = GoogleCalendarService.shared.lastError {
            lastError = "Calendar refresh failed: \(error). Retry cleanup after reconnecting."
            return
        }
        guard !GoogleCalendarService.shared.writeBackCandidates.isEmpty else {
            lastError = "No writable calendars were loaded. Reconnect the affected accounts and retry."
            return
        }
        cleanupRemovedCount = await removeEveryOwnedBlock(reason: "requested cleanup")
        if lastError == nil {
            cleanupPending = false
            UserDefaults.standard.set(false, forKey: "banana.busyCleanupPending")
        }
    }

    @discardableResult
    private func removeEveryOwnedBlock(reason: String) async -> Int {
        let google = GoogleCalendarService.shared
        let (windowStart, windowEnd) = Self.ownershipWindow()
        var removed = 0
        for calendar in google.writeBackCandidates {
            guard let raw = GoogleCalendarIDs.rawCalendarID(from: calendar.infoID) else { continue }
            let owned: [String: [GoogleCalendarService.OwnedBlock]]
            do {
                owned = try await google.ownedBusyBlockDetails(
                    calendarID: raw, variant: Self.scheme, from: windowStart, to: windowEnd, allDates: true)
            } catch {
                lastError = "Couldn’t read Banana’s blocks on \(calendar.titles.first ?? "a calendar"): \(error.localizedDescription)"
                continue
            }
            for (itemID, blocks) in owned {
                var removedAllCopies = true
                for block in blocks {
                    let eventID = block.eventID
                    guard BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: calendar.isOwner,
                        recordedEventID: ledger[ledgerKey(appItemID: itemID, calendarID: calendar.infoID)]?.eventIdentifier,
                        eventID: eventID, creatorEmail: block.creatorEmail,
                        accountEmails: Set(google.accounts.map(\.email))) else { continue }
                    do {
                        try await google.deleteBusyBlock(calendarID: raw, eventID: eventID, expectedETag: block.etag)
                        removed += 1
                    } catch {
                        removedAllCopies = false
                        lastError = "Couldn’t remove a Banana busy block: \(error.localizedDescription)"
                    }
                }
                if removedAllCopies {
                    ledger[ledgerKey(appItemID: itemID, calendarID: calendar.infoID)] = nil
                }
            }
        }
        saveLedger()
        Log.writeBack.notice("[writeback] \(reason, privacy: .public): removed \(removed, privacy: .public) owned block(s)")
        return removed
    }

    private func recordUserPreference() {
        hasWriteBackPreference = true
        defaults.set(true, forKey: DefaultsKey.userConfigured)
    }

    var questionSettled: Bool {
        WriteBackStart.settled(questionAnswered: questionAnswered,
                               hasPreference: hasWriteBackPreference,
                               sharedChoice: SmartScheduleStore.shared.settings.writeBackEnabled)
    }

    var needsAnswer: Bool {
        WriteBackStart.needsAnswer(connected: calendarAuthorized,
                                   ownsACalendar: writableCalendars.contains(where: \.isOwner),
                                   questionAnswered: questionAnswered,
                                   hasPreference: hasWriteBackPreference,
                                   sharedChoice: SmartScheduleStore.shared.settings.writeBackEnabled)
    }

    func answerQuestion() {
        questionAnswered = true
        defaults.set(true, forKey: DefaultsKey.questionAnswered)
        refreshCalendars()
    }

    func resolvedDestinationIDs(excluding excludedCalendarIDs: Set<String>,
                                includingShared includedShared: Set<String>,
                                live: Bool? = nil) -> [String] {
        targetCalendarIDs(excluding: excludedCalendarIDs,
                          includingShared: includedShared,
                          live: live)
    }

    func setupReadiness(isLoading: Bool,
                        excludedIDs: Set<String>,
                        includedShared: Set<String>) -> WriteBackSetupReadiness {
        let candidates: [WriteBackDestinations.Calendar]
        #if DEBUG
        candidates = usesInjectedPreviewCalendars ? [] : GoogleCalendarService.shared.writeBackCandidates
        #else
        candidates = GoogleCalendarService.shared.writeBackCandidates
        #endif
        let calendars = candidates.isEmpty
            ? writableCalendars.map {
                WriteBackDestinations.Calendar(
                    infoID: $0.id,
                    titles: [$0.title],
                    accountEmail: $0.sourceTitle,
                    isOwner: $0.isOwner,
                    isPrimary: isPrimary($0.id)
                )
            }
            : candidates
        return WriteBackSetupReadiness.evaluate(
            calendars: calendars,
            isLoading: isLoading,
            excludedIDs: excludedIDs,
            excludedIdentities: migratedExclusionIdentities,
            includedShared: includedShared,
            everyOwnCalendar: everyOwnCalendarStartsOn
        )
    }

    @discardableResult
    func enableFromSetup(excluding excludedCalendarIDs: Set<String>,
                         includingShared includedShared: Set<String>) -> Bool {
        guard !cleanupPending && !cleanupRunning else {
            lastError = "Finish removing Banana\u{2019}s old busy copies before enabling copying again."
            return false
        }
        refreshCalendars()
        guard calendarAuthorized else {
            lastError = "Connect a Google account before enabling write-back."
            enabled = false
            return false
        }
        let destinations = targetCalendarIDs(excluding: excludedCalendarIDs,
                                             includingShared: includedShared,
                                             live: true)
        guard !destinations.isEmpty else {
            lastError = writableCalendars.isEmpty
                ? "No writable Google calendars are available."
                : "Select at least one calendar to enable busy copies."
            enabled = false
            return false
        }
        recordUserPreference()
        questionAnswered = true
        defaults.set(true, forKey: DefaultsKey.questionAnswered)
        if selectedCalendar == nil || !destinations.contains(liveCalendarID ?? "") {
            liveCalendarID = destinations.first { id in
                writableCalendars.first(where: { $0.id == id })?.isOwner == true && isPrimary(id)
            } ?? destinations.first { id in
                writableCalendars.first(where: { $0.id == id })?.isOwner == true
            } ?? destinations.first
        }
        goLive = true
        enabled = true
        lastError = nil
        SmartScheduleStore.shared.settings.startCopyingBusyTime()
        SmartScheduleStore.shared.settings.writeBackCalendarID = liveCalendarID.flatMap(Self.syncableCalendarID)
        return true
    }

    private func enableDefaultWriteBackIfNeeded() {
        guard WriteBackStart.mayStartByDefault(questionAnswered: questionAnswered,
                                               hasPreference: hasWriteBackPreference,
                                               sharedChoice: SmartScheduleStore.shared.settings.writeBackEnabled),
              calendarAuthorized else { return }
        guard let destination = writableCalendars.first(where: { $0.isOwner && isPrimary($0.id) })
                ?? writableCalendars.first(where: \.isOwner) else { return }
        hasWriteBackPreference = true
        liveCalendarID = destination.id
        goLive = true
        enabled = true
        lastError = nil
        SmartScheduleStore.shared.settings.startCopyingBusyTime()
        SmartScheduleStore.shared.settings.writeBackCalendarID = destination.id
    }

    private struct DesiredBlock {
        let appItemID: AppItemID
        let calendarID: String
        let title: String
        let start: Date
        let end: Date
        var isAllDay = false
        var sourceCalendarID: String? = nil
        var sources: [String] = []
        var travelInputs: [String]? = nil

        var ledgerKey: String { "\(appItemID)\u{1F}\(calendarID)" }
        var refreshable: Bool { travelInputs != nil }
        var inputs: String {
            if let travelInputs { return GoogleBusyBlocks.inputsHash([appItemID, calendarID, title] + travelInputs) }
            return GoogleBusyBlocks.inputsHash([appItemID, calendarID,
                GoogleBusyBlocks.content(title: title, start: start, end: end, isAllDay: isAllDay)] + sources)
        }
    }

    private static func travelInputs(of occurrence: Occurrence) -> [String]? {
        guard occurrence.id.hasPrefix("travel-") else { return nil }
        func place(_ latitude: Double?, _ longitude: Double?) -> String {
            guard let latitude, let longitude else { return "" }
            return String(format: "%.3f,%.3f", latitude, longitude)
        }
        guard let detail = occurrence.travel else { return [] }
        return [detail.mode.rawValue, detail.query ?? detail.placeName ?? "",
                place(detail.latitude, detail.longitude), place(detail.originLatitude, detail.originLongitude)]
    }

    @discardableResult
    func sync(
        _ occurrences: [Occurrence],
        existingBusyIntervals: [CalendarBusyInterval] = [],
        excluding excludedCalendarIDs: Set<String> = [],
        includingShared includedSharedCalendarIDs: Set<String> = [],
        reserveTaskTime: Bool = true,
        sourcesHealthy: Bool,
        remindersWereRead: Bool,
        sourceExcluding sourceExcludedCalendarIDs: Set<String>? = nil
    ) async -> Int {
        self.reserveTaskTime = reserveTaskTime
        ownedReads = OwnedReadCount()
        capture(PlanInputs(occurrences: occurrences, existingBusyIntervals: existingBusyIntervals,
                           excluded: excludedCalendarIDs, includedShared: includedSharedCalendarIDs,
                           reserveTaskTime: reserveTaskTime, sourcesHealthy: sourcesHealthy,
                           remindersWereRead: remindersWereRead))
        guard enabled else { return 0 }
        guard !Self.isDiagnosticLaunch else { return 0 }
        guard !passInFlight else {
            passRequestedWhileBusy = true
            return 0
        }
        coalescedRestartTask?.cancel()
        coalescedRestartTask = nil
        passInFlight = true
        defer {
            passInFlight = false
            if passRequestedWhileBusy {
                passRequestedWhileBusy = false
                coalescedRestartStreak += 1
                let delay = BusyCopyPass.coalescedRestartDelay(streak: coalescedRestartStreak)
                coalescedRestartTask?.cancel()
                coalescedRestartTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, let self else { return }
                    self.coalescedRestartTask = nil
                    OccurrenceStore.shared.requestRecompute(reason: "write-back pass coalesced")
                }
            } else {
                coalescedRestartStreak = 0
            }
        }
        guard !cleanupPending && !cleanupRunning else {
            lastError = "Finish removing Banana’s old busy copies before enabling copying again."
            return 0
        }
        refreshCalendars()
        guard calendarAuthorized else { return 0 }

        await adoptLegacyBlocksIfNeeded()
        guard adoptionPermitsWriting else {
            Log.writeBack.notice("[writeback] paused — legacy blocks need adopting first")
            return 0
        }

        let trace = Signpost.begin("calendarWriteBack")
        defer { Signpost.end(trace) }
        let destinations = targetCalendarIDs(excluding: excludedCalendarIDs,
                                             includingShared: includedSharedCalendarIDs)
        guard !destinations.isEmpty else {
            lastError = goLive
                ? "No included writable calendars are available."
                : "Create a calendar named “Banana” to enable write-back (test mode writes only there)."
            DiagnosticJournal.shared.record(
                operation: "calendar.writeBack",
                name: "no_writable_calendars",
                attributes: ["go_live": goLive ? "true" : "false"])
            return 0
        }
        lastError = nil
        unsettledError = nil

        let desired = desiredBlocks(
            from: occurrences,
            destinations: destinations,
            existingBusyIntervals: existingBusyIntervals)
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "calendar.writeBack",
            attributes: [
                "occurrence_count": String(occurrences.count),
                "calendar_count": String(destinations.count),
                "desired_block_count": String(desired.count),
                "existing_busy_count": String(existingBusyIntervals.count),
                "sources_healthy": sourcesHealthy ? "true" : "false",
            ])
        let written = await reconcile(desired, destinations: destinations,
                                      sourcesHealthy: sourcesHealthy,
                                      removals: BusyCopyRemovals(remindersWereRead: remindersWereRead,
                                                                 reservesTaskTime: reserveTaskTime,
                                                                 chosenCalendars: Set(destinations),
                                                                 choiceIsKnown: goLive && calendarChoiceIsKnown))
        let failure = lastError ?? unsettledError
        DiagnosticJournal.shared.finish(
            diagnostic,
            status: failure == nil ? .succeeded : .failed,
            reason: failure == nil ? (written > 0 ? "google_written" : "already_reconciled")
                : "write_back_failed",
            attributes: ["written": String(written), "error": failure ?? ""])
        if failure == nil { lastSyncDate = Date() }
        if failure == nil, sourcesHealthy { settled() }
        if failure == nil, sourcesHealthy, goLive, let sourceExcludedCalendarIDs {
            await sweepCopiesIfDue(sourceExcluding: sourceExcludedCalendarIDs)
        }
        return written
    }

    private static let sweepInterval: TimeInterval = 6 * 3600

    private func sweepCopiesIfDue(sourceExcluding excluded: Set<String>) async {
        let now = Date()
        let last = defaults.object(forKey: DefaultsKey.lastSweep) as? Date
        let lastVariantSweep = defaults.object(forKey: DefaultsKey.lastVariantSweep) as? Date
        let variantSweep = Self.variant == .production
            && (lastVariantSweep.map { now.timeIntervalSince($0) >= Self.sweepInterval } ?? true)
        guard variantSweep || !sweepRemovalGate.pendingSince.isEmpty || last.map({ now.timeIntervalSince($0) >= Self.sweepInterval }) ?? true
        else { return }
        let google = GoogleCalendarService.shared
        var copies: [String: [BusyCopyPlanner.Owned]] = [:]
        var calendarOf: [String: String] = [:]
        var ownedTotal = 0
        var variantSweepComplete = true
        for calendarID in google.writeBackCandidates.map(\.infoID).sorted() {
            guard let raw = GoogleCalendarIDs.rawCalendarID(from: calendarID) else { continue }
            let owned: [String: [GoogleCalendarService.OwnedBlock]]
            do {
                owned = try await ours(google.ownedBusyBlockDetails(calendarID: raw, variant: Self.scheme,
                                                                    from: now, to: now, allDates: true), on: calendarID)
            } catch where GoogleCalendarService.isCalendarGone(error) {
                continue
            } catch {
                Log.writeBack.notice("[writeback] sweep skipped: a calendar's copies could not be read")
                return
            }
            if variantSweep {
                let completed = await removeBetaShadows(calendarID: calendarID, rawCalendarID: raw,
                                                        production: owned.values.flatMap { $0 }, now: now)
                variantSweepComplete = completed && variantSweepComplete
            }
            for (itemID, blocks) in owned {
                ownedTotal += blocks.count
                for block in blocks {
                    calendarOf[block.eventID] = calendarID
                    copies[itemID, default: []].append(BusyCopyPlanner.Owned(
                        eventID: block.eventID, etag: block.etag, end: block.end, start: block.start))
                }
            }
        }
        if variantSweep && variantSweepComplete { defaults.set(now, forKey: DefaultsKey.lastVariantSweep) }
        var qualifying = Set<String>()
        if let earliest = BusyCopySweep.earliestStart(copies: copies, now: now) {
            let read = await google.windowFetch(from: Calendar.current.startOfDay(for: earliest), to: now,
                                                excluding: excluded,
                                                allDay: SmartScheduleStore.shared.settings.allDayChoice)
            guard read.isComplete else {
                Log.writeBack.notice("[writeback] sweep skipped: the events could not all be read")
                return
            }
            qualifying = MirrorSources.qualifying(meetings: read.window.meetings, allDay: read.window.allDayEvents)
        }
        let unwanted = BusyCopySweep.unwanted(copies: copies, qualifying: qualifying, now: now)
        var byKey: [String: (calendarID: String, blocks: [BusyCopyPlanner.Owned])] = [:]
        for (itemID, blocks) in unwanted {
            for block in blocks {
                guard let calendarID = calendarOf[block.eventID] else { continue }
                byKey[ledgerKey(appItemID: itemID, calendarID: calendarID), default: (calendarID, [])].blocks.append(block)
            }
        }
        var confirmed = sweepRemovalGate.review(unwanted: Set(byKey.keys), sourcesHealthy: true, now: now)
        if !confirmed.isEmpty, MassRemovalGuard.shouldHold(removing: confirmed.count, owned: ownedTotal),
           !approveHeldRemovalsOnNextPass {
            heldRemovalCount = confirmed.count
            Log.writeBack.notice("[writeback] sweep HOLDING \(confirmed.count, privacy: .public) removal(s) of \(ownedTotal, privacy: .public) copies — waiting for confirmation")
            confirmed = []
        } else if !confirmed.isEmpty {
            approveHeldRemovalsOnNextPass = false
        }
        var removed = 0
        for key in confirmed.sorted() {
            guard let target = byKey[key], let raw = GoogleCalendarIDs.rawCalendarID(from: target.calendarID) else { continue }
            var allGone = true
            for block in target.blocks {
                do {
                    try await google.deleteBusyBlock(calendarID: raw, eventID: block.eventID, expectedETag: block.etag)
                    removed += 1
                    lastSelfCommit = Date()
                } catch {
                    allGone = false
                    report("Couldn’t remove a busy block from a Google calendar", error)
                }
            }
            if allGone { ledger[key] = nil }
        }
        sweepRemovalGate.forget(confirmed)
        saveLedger()
        if !byKey.isEmpty || removed > 0 {
            Log.writeBack.notice("[writeback] sweep: \(byKey.count, privacy: .public) unwanted at any date, removed \(removed, privacy: .public), awaiting confirmation \(self.sweepRemovalGate.pendingSince.count, privacy: .public)")
            PlaybackDiagnostics.shared.log("writeback: sweep", "\(byKey.count) copies no longer called for, removed \(removed), \(sweepRemovalGate.pendingSince.count) waiting for a second look")
        }
        if sweepRemovalGate.pendingSince.isEmpty { defaults.set(now, forKey: DefaultsKey.lastSweep) }
    }

    private func removeBetaShadows(calendarID: String, rawCalendarID: String,
                                   production: [GoogleCalendarService.OwnedBlock], now: Date) async -> Bool {
        let google = GoogleCalendarService.shared
        let accounts = Set(google.accounts.map { $0.email.lowercased() })
        let coverage = Set(production.compactMap {
            BusyVariantShadows.Copy(content: $0.content, creator: $0.creatorEmail, blocksTime: $0.blocksTime)
        }.filter { accounts.contains($0.creator) })
        guard !coverage.isEmpty else { return true }

        do {
            let beta = try await ours(google.ownedBusyBlockDetails(
                calendarID: rawCalendarID, variant: CalendarWriteBackVariant.beta.markerScheme,
                from: now, to: now, allDates: true), on: calendarID)
            let shadows = beta.values.joined().filter { block in
                guard let copy = BusyVariantShadows.Copy(content: block.content, creator: block.creatorEmail,
                                                         blocksTime: block.blocksTime) else { return false }
                return coverage.contains(copy)
            }
            var removed = 0
            for block in shadows.sorted(by: {
                let leftPast = $0.end < now, rightPast = $1.end < now
                if leftPast != rightPast { return !leftPast }
                return $0.start < $1.start
            }).prefix(40) {
                do {
                    try await google.deleteBusyBlock(calendarID: rawCalendarID, eventID: block.eventID, expectedETag: block.etag)
                    lastSelfCommit = Date()
                    removed += 1
                } catch {
                    Log.writeBack.notice("[writeback] Beta shadow cleanup will retry a failed deletion")
                }
            }
            if removed > 0 {
                Log.writeBack.notice("[writeback] removed \(removed, privacy: .public) Beta duplicates of production busy blocks")
            }
            return removed == shadows.count
        } catch {
            Log.writeBack.notice("[writeback] Beta shadow cleanup will retry after a failed calendar operation")
            return false
        }
    }

    private static func ownershipWindow(now: Date = Date()) -> (Date, Date) {
        (now.addingTimeInterval(-7 * 86_400),
         now.addingTimeInterval(Double(OccurrenceStore.writeBackTravelHorizonDays + 14) * 86_400))
    }

    private var calendarChoiceIsKnown: Bool { SmartScheduleStore.shared.syncSettingsUpdatedAt != nil }

    private func reconcile(_ desired: [DesiredBlock], destinations: [String],
                           sourcesHealthy: Bool, removals: BusyCopyRemovals) async -> Int {
        let google = GoogleCalendarService.shared
        let variant = Self.scheme
        let byCalendar = Dictionary(grouping: desired, by: \.calendarID)
        var calendarIDs = Set(destinations)
        calendarIDs.formUnion(google.writeBackCandidates.map(\.infoID))
        let ledgerCalendars = Set(ledger.values.map(\.calendarID).filter(GoogleCalendarIDs.isCalendarInfoID))
        let listed = Set(google.allCalendarInfos.map(\.id))
        let vanished = WriteBackDestinations.vanishedCalendars(
            remembered: ledgerCalendars, listed: listed, listIsComplete: !google.hasDegradedSources)
        if !vanished.isEmpty {
            let before = ledger.count
            ledger = ledger.filter { !vanished.contains($0.value.calendarID) }
            Log.writeBack.notice("[writeback] \(vanished.count, privacy: .public) calendar(s) no longer exist in Google; forgot \(before - self.ledger.count, privacy: .public) ledger entries")
        }
        calendarIDs.formUnion(ledgerCalendars.subtracting(vanished).intersection(listed))
        if !goLive {
            calendarIDs = Set(destinations)
        }
        let (windowStart, windowEnd) = Self.ownershipWindow()

        var writtenCount = 0
        var everyOwnedReadSucceeded = true
        var unwanted: [String: (calendarID: String, blocks: [GoogleCalendarService.OwnedBlock])] = [:]
        var ownedTotal = 0
        var heldTravel = 0
        let now = Date()
        var memory = readMemory
        defer { if memory != readMemory { readMemory = memory } }
        var toRead: [String] = []
        for calendarID in calendarIDs.sorted() {
            guard let raw = GoogleCalendarIDs.rawCalendarID(from: calendarID) else { continue }
            let shared = google.ownedBusyBlocksInSharedRead(
                calendarID: raw, variant: variant, from: windowStart, to: windowEnd, now: now)
                .map { ours($0, on: calendarID) }
            if let shared, OwnedBlockReads.sharedReadSettles(
                calendarID: calendarID, desired: Self.planned(byCalendar[calendarID] ?? []),
                shared: Self.planned(shared), recorded: recordedWrites(on: calendarID), memory: memory, now: now,
                clearingPast: removals.clearsPast(on: calendarID), keeping: { removals.keeps($0, on: calendarID) }) {
                ownedTotal += Self.upcoming(shared, after: now)
            } else {
                toRead.append(calendarID)
            }
        }
        ownedReads = OwnedReadCount(read: toRead.count, of: calendarIDs.count)
        let readOwned: @MainActor (String) async throws -> [String: [GoogleCalendarService.OwnedBlock]] = { calendarID in
            try await google.ownedBusyBlockDetails(
                calendarID: GoogleCalendarIDs.rawCalendarID(from: calendarID) ?? calendarID,
                variant: variant, from: windowStart, to: windowEnd)
        }
        let readAt = Date()
        var answers = await OwnedBlockReads.together(toRead, read: readOwned)
        var mustRestart = false

        for calendarID in toRead {
            if Date().timeIntervalSince(readAt) > OwnedBlockReads.answerTrustAge {
                answers[calendarID] = await OwnedBlockReads.together([calendarID], read: readOwned)[calendarID]
            }
            guard let raw = GoogleCalendarIDs.rawCalendarID(from: calendarID), let answer = answers[calendarID] else { continue }
            let ownedDetails: [String: [GoogleCalendarService.OwnedBlock]]
            do {
                ownedDetails = ours(try answer.get(), on: calendarID)
            } catch where GoogleCalendarService.isCalendarGone(error) {
                google.noteCalendarGone()
                ledger = ledger.filter { $0.value.calendarID != calendarID }
                continue
            } catch {
                everyOwnedReadSucceeded = false
                memory.disturbed(calendarID)
                report("Couldn’t read Banana’s blocks on a Google calendar", error)
                continue
            }
            ownedTotal += Self.upcoming(ownedDetails, after: now)

            let wanted = byCalendar[calendarID] ?? []
            let plan = Self.plan(wanted, owned: ownedDetails, recorded: recordedWrites(on: calendarID), now: now,
                                 clearingPast: removals.clearsPast(on: calendarID), keeping: { removals.keeps($0, on: calendarID) })
            heldTravel += plan.held.count
            if plan.leavesGoogleAsItIs { memory.liveReadNeededNothing(calendarID, at: now) } else { memory.disturbed(calendarID) }
            for extra in plan.duplicates {
                do {
                    try await google.deleteBusyBlock(calendarID: raw, eventID: extra.eventID, expectedETag: extra.etag)
                    lastSelfCommit = Date()
                } catch {
                    report("Couldn’t remove a duplicate busy block", error)
                }
            }
            for match in plan.matches {
                let block = wanted[match.index]
                let known = ledger[block.ledgerKey]
                if known?.eventIdentifier == match.eventID, known?.writtenETag == match.etag,
                   known?.writtenHash == Self.hash(block) { continue }
                ledger[block.ledgerKey] = LedgerEntry(appItemID: block.appItemID, eventIdentifier: match.eventID,
                                                      calendarID: calendarID, writtenHash: Self.hash(block),
                                                      writtenETag: match.etag)
            }
            for write in plan.writes {
                let verdict = self.verdict(for: calendarID, started: now)
                if verdict == .startAgain {
                    mustRestart = true
                    passRequestedWhileBusy = true
                }
                guard verdict == .go else { break }
                let (index, versionWritten): (Int, String?) = switch write {
                case .update(let index, _, let etag): (index, etag)
                case .create(let index): (index, nil)
                }
                let refusalKey = wanted[index].ledgerKey
                let fingerprint = Self.hash(wanted[index])
                if refusals.holds(refusalKey, fingerprint: fingerprint, etag: versionWritten, now: now) { continue }
                do {
                    switch write {
                    case .update(let index, let keep, let etag):
                        let block = wanted[index]
                        let writtenETag = try await google.updateBusyBlock(
                            calendarID: raw, eventID: keep,
                            title: block.title, start: block.start, end: block.end, isAllDay: block.isAllDay,
                            appItemID: block.appItemID, variant: variant, expectedETag: etag,
                            sources: block.sources, writer: writerID, inputs: block.inputs)
                        ledger[block.ledgerKey] = LedgerEntry(appItemID: block.appItemID, eventIdentifier: keep,
                                                              calendarID: calendarID, writtenHash: Self.hash(block), writtenETag: writtenETag)
                    case .create(let index):
                        let block = wanted[index]
                        let created = try await google.createBusyBlockWithVersion(
                            calendarID: raw, title: block.title,
                            start: block.start, end: block.end, isAllDay: block.isAllDay,
                            appItemID: block.appItemID, variant: variant, sources: block.sources,
                            writer: writerID, inputs: block.inputs)
                        ledger[block.ledgerKey] = LedgerEntry(appItemID: block.appItemID, eventIdentifier: created.id,
                                                              calendarID: calendarID, writtenHash: Self.hash(block), writtenETag: created.etag)
                    }
                    writtenCount += 1
                    lastSelfCommit = Date()
                    refusals.clear(refusalKey)
                } catch {
                    if let status = GoogleCalendarService.refusalStatus(error), BusyCopyRefusals.isRefusal(status: status) {
                        refusals.refuse(refusalKey, fingerprint: fingerprint, etag: versionWritten, now: now)
                    }
                    report("Couldn’t write a busy block to a Google calendar", error)
                }
            }
            if mustRestart { break }

            for (itemID, planned) in plan.unwanted {
                let removableIDs = Set(planned.map(\.eventID))
                let current = (ownedDetails[itemID] ?? []).filter { removableIDs.contains($0.eventID) }
                guard !current.isEmpty else { continue }
                unwanted[ledgerKey(appItemID: itemID, calendarID: calendarID)] = (calendarID, current)
            }
        }

        if mustRestart {
            saveLedger()
            return writtenCount
        }

        if heldTravel > 0 {
            Log.writeBack.notice("[writeback] left \(heldTravel, privacy: .public) travel block(s) as written: same inputs, recently updated or moved under five minutes")
        }
        let healthy = sourcesHealthy && everyOwnedReadSucceeded
        let reviewed = removalGate.review(unwanted: Set(unwanted.keys), sourcesHealthy: healthy,
                                          now: Date())
        let split = ChosenRemovals.split(reviewed, calendarOf: { unwanted[$0]?.calendarID }, chosen: Set(destinations),
                                         choiceIsKnown: removals.choiceIsKnown)
        let leaving = unwanted.values.filter { !destinations.contains($0.calendarID) }.count
        if removingCount != leaving { removingCount = leaving }
        var confirmed = split.unexpected
        if !healthy {
            Log.writeBack.notice("[writeback] a calendar source is unreadable — creating/updating only, removing nothing this pass")
        }
        if !confirmed.isEmpty,
           MassRemovalGuard.shouldHold(removing: confirmed.count, owned: ownedTotal),
           !approveHeldRemovalsOnNextPass {
            heldRemovalCount = confirmed.count
            Log.writeBack.notice("[writeback] HOLDING \(confirmed.count, privacy: .public) removal(s) of \(ownedTotal, privacy: .public) owned — waiting for confirmation")
            confirmed = []
        } else if !confirmed.isEmpty {
            heldRemovalCount = 0
            approveHeldRemovalsOnNextPass = false
        } else if heldRemovalCount != 0, healthy {
            heldRemovalCount = 0
        }
        confirmed.formUnion(split.asked)

        var removedIDs: [String] = []
        for key in confirmed.sorted() {
            guard let target = unwanted[key],
                  let raw = GoogleCalendarIDs.rawCalendarID(from: target.calendarID) else { continue }
            let verdict = self.verdict(for: target.calendarID, started: now)
            if verdict == .startAgain {
                passRequestedWhileBusy = true
                break
            }
            if split.asked.contains(key), verdict == .go { continue }
            memory.disturbed(target.calendarID)
            var allGone = true
            for block in target.blocks {
                do {
                    try await google.deleteBusyBlock(calendarID: raw, eventID: block.eventID, expectedETag: block.etag)
                    lastSelfCommit = Date()
                } catch {
                    allGone = false
                    report("Couldn’t remove a busy block from a Google calendar", error)
                }
            }
            if allGone {
                ledger[key] = nil
                removedIDs.append(key.components(separatedBy: "\u{1F}").first ?? key)
            }
        }
        removalGate.forget(confirmed)
        let stillLeaving = max(0, leaving - split.asked.count)
        if removingCount != stillLeaving { removingCount = stillLeaving }
        if !unwanted.isEmpty || !removedIDs.isEmpty {
            Log.writeBack.notice("[writeback] unwanted \(unwanted.count, privacy: .public), removed \(removedIDs.count, privacy: .public), awaiting confirmation \(self.removalGate.pendingSince.count, privacy: .public)")
            if !removedIDs.isEmpty {
                Log.writeBack.notice("[writeback] removed item ids: \(Array(Set(removedIDs)).sorted().joined(separator: ","), privacy: .public)")
            }
        }
        saveLedger()
        return writtenCount
    }

    private func verdict(for calendarID: String, started: Date) -> BusyCopyPass.Verdict {
        let settings = SmartScheduleStore.shared.settings
        return BusyCopyPass.verdict(
            calendarID: calendarID,
            chosen: targetCalendarIDs(excluding: settings.writeBackExcludedCalendarIDs,
                                      includingShared: settings.writeBackSharedCalendarIDs),
            enabled: enabled, started: started, now: Date())
    }

    private func ours(_ owned: [String: [GoogleCalendarService.OwnedBlock]],
                      on calendarID: String) -> [String: [GoogleCalendarService.OwnedBlock]] {
        let google = GoogleCalendarService.shared
        if google.writeBackCandidates.first(where: { $0.infoID == calendarID })?.isOwner == true { return owned }
        let recorded = Set(ledger.values.filter { $0.calendarID == calendarID }.map(\.eventIdentifier))
        let accounts = Set(google.accounts.map(\.email))
        return owned.compactMapValues { blocks in
            let mine = blocks.filter {
                BusyBlockCleanupPolicy.isOurs(calendarIsOwner: false, eventID: $0.eventID, recordedEventIDs: recorded,
                                              creatorEmail: $0.creatorEmail, accountEmails: accounts)
            }
            return mine.isEmpty ? nil : mine
        }
    }

    private static func upcoming(_ owned: [String: [GoogleCalendarService.OwnedBlock]], after now: Date) -> Int {
        owned.values.reduce(0) { $0 + $1.filter { $0.end > now }.count }
    }

    private static func planned(_ wanted: [DesiredBlock]) -> [BusyCopyPlanner.Desired] {
        wanted.map {
            BusyCopyPlanner.Desired(appItemID: $0.appItemID, ledgerKey: $0.ledgerKey, fingerprint: hash($0),
                                    content: GoogleBusyBlocks.content(title: $0.title, start: $0.start,
                                                                      end: $0.end, isAllDay: $0.isAllDay),
                                    sources: Set($0.sources), inputs: $0.inputs,
                                    refreshable: $0.refreshable, start: $0.start, end: $0.end)
        }
    }

    private static func planned(_ owned: [String: [GoogleCalendarService.OwnedBlock]]) -> [String: [BusyCopyPlanner.Owned]] {
        owned.mapValues {
            $0.map { BusyCopyPlanner.Owned(eventID: $0.eventID, etag: $0.etag, end: $0.end, content: $0.content,
                                           start: $0.start, blocksTime: $0.blocksTime, sources: $0.sources,
                                           inputs: $0.inputs, updated: $0.updated) }
        }
    }

    private static func plan(_ wanted: [DesiredBlock], owned: [String: [GoogleCalendarService.OwnedBlock]],
                             recorded: [String: BusyCopyPlanner.Recorded], now: Date,
                             clearingPast: Bool, keeping isKept: (String) -> Bool) -> BusyCopyPlanner.CalendarPlan {
        BusyCopyPlanner.plan(desired: planned(wanted), owned: planned(owned), recorded: recorded, now: now,
                             clearingPast: clearingPast, keeping: isKept)
    }

    private static func hash(_ block: DesiredBlock) -> Int {
        let fingerprint = [
            block.title,
            String(block.start.timeIntervalSinceReferenceDate.bitPattern),
            String(block.end.timeIntervalSinceReferenceDate.bitPattern),
            block.calendarID,
        ].joined(separator: "\u{1F}") + (block.isAllDay ? "\u{1F}allDay" : "")
            + (block.sources.isEmpty ? "" : "\u{1F}" + block.sources.joined(separator: ","))
        var value: UInt64 = 14_695_981_039_346_656_037
        for byte in fingerprint.utf8 {
            value ^= UInt64(byte)
            value &*= 1_099_511_628_211
        }
        return Int(bitPattern: UInt(value))
    }

    private func recordedWrites(on calendarID: String) -> [String: BusyCopyPlanner.Recorded] {
        var recorded: [String: BusyCopyPlanner.Recorded] = [:]
        for (key, entry) in ledger where entry.calendarID == calendarID {
            recorded[key] = BusyCopyPlanner.Recorded(eventID: entry.eventIdentifier,
                                                     fingerprint: entry.writtenHash, etag: entry.writtenETag)
        }
        return recorded
    }

    struct PlanInputs {
        let occurrences: [Occurrence]
        let existingBusyIntervals: [CalendarBusyInterval]
        let excluded: Set<String>
        let includedShared: Set<String>
        let reserveTaskTime: Bool
        let sourcesHealthy: Bool
        let remindersWereRead: Bool
    }

    enum PreviewFailure: Error, Equatable {
        case notConnected, noCalendars, notReady, unreadable

        var message: String {
            switch self {
            case .notConnected: "Connect a Google calendar first."
            case .noCalendars: "None of your calendars can take copies."
            case .notReady: "Your calendars are still loading."
            case .unreadable: "Some calendars couldn\u{2019}t be read."
            }
        }
    }

    enum CopyAnswer: Equatable {
        case enabled
        case changed(BusyCopyPreview)
        case failed(String)
    }

    private var waitingForInputs: [UUID: CheckedContinuation<PlanInputs?, Never>] = [:]

    private func capture(_ inputs: PlanInputs) {
        guard !waitingForInputs.isEmpty else { return }
        let waiting = waitingForInputs
        waitingForInputs = [:]
        for continuation in waiting.values { continuation.resume(returning: inputs) }
    }

    private func nextInputs(timeout: Duration) async -> PlanInputs? {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waitingForInputs[id] = continuation
            OccurrenceStore.shared.requestRecompute(reason: "busy copy preview")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.waitingForInputs.removeValue(forKey: id)?.resume(returning: nil)
            }
        }
    }

    func previewCopies() async -> Result<BusyCopyPreview, PreviewFailure> {
        #if DEBUG
        if let sample = Self.samplePreview { return .success(sample) }
        #endif
        refreshCalendars()
        guard calendarAuthorized else { return .failure(.notConnected) }
        guard let inputs = await nextInputs(timeout: .seconds(20)) else { return .failure(.notReady) }
        guard inputs.sourcesHealthy else { return .failure(.unreadable) }
        let destinations = targetCalendarIDs(excluding: inputs.excluded, includingShared: inputs.includedShared, live: true)
        guard !destinations.isEmpty else { return .failure(.noCalendars) }
        let desired = desiredBlocks(from: inputs.occurrences, destinations: destinations,
                                    existingBusyIntervals: inputs.existingBusyIntervals)
        let removals = BusyCopyRemovals(remindersWereRead: inputs.remindersWereRead,
                                        reservesTaskTime: inputs.reserveTaskTime,
                                        chosenCalendars: Set(destinations), choiceIsKnown: calendarChoiceIsKnown)
        let byCalendar = Dictionary(grouping: desired, by: \.calendarID)
        let google = GoogleCalendarService.shared
        let titles = Dictionary(google.allCalendarInfos.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let (windowStart, windowEnd) = Self.ownershipWindow()
        let now = Date()
        var preview = BusyCopyPreview(destinations: [], sources: [])
        var sourceIDs: [String?] = []
        for calendarID in Set(destinations).union(google.writeBackCandidates.map(\.infoID)).sorted() {
            guard let raw = GoogleCalendarIDs.rawCalendarID(from: calendarID) else { continue }
            let owned: [String: [GoogleCalendarService.OwnedBlock]]
            do {
                owned = try await ours(google.ownedBusyBlockDetails(calendarID: raw, variant: Self.scheme,
                                                                    from: windowStart, to: windowEnd), on: calendarID)
            } catch where GoogleCalendarService.isCalendarGone(error) {
                continue
            } catch {
                return .failure(.unreadable)
            }
            let wanted = byCalendar[calendarID] ?? []
            let plan = Self.plan(wanted, owned: owned, recorded: recordedWrites(on: calendarID), now: now,
                                 clearingPast: removals.clearsPast(on: calendarID), keeping: { removals.keeps($0, on: calendarID) })
            for write in plan.writes {
                let block: DesiredBlock
                switch write {
                case .create(let index), .update(let index, _, _): block = wanted[index]
                }
                preview.start = min(preview.start ?? block.start, block.start)
                preview.end = max(preview.end ?? block.end, block.end)
                if !sourceIDs.contains(block.sourceCalendarID) { sourceIDs.append(block.sourceCalendarID) }
            }
            guard destinations.contains(calendarID) || plan.removals > 0 else { continue }
            preview.destinations.append(BusyCopyPreview.Destination(
                id: calendarID, title: titles[calendarID] ?? "Calendar",
                creates: plan.creates, updates: plan.updates, removals: plan.removals))
        }
        preview.sources = sourceIDs.map { $0.flatMap { titles[$0] } ?? "Banana" }
        return .success(preview)
    }

    func turnOnCopies(shown: BusyCopyPreview) async -> CopyAnswer {
        #if DEBUG
        if Self.samplePreview != nil { questionAnswered = true; return .enabled }
        #endif
        switch await previewCopies() {
        case .failure(let failure):
            return .failed(failure.message)
        case .success(let fresh):
            guard shown.agrees(with: fresh) else { return .changed(fresh) }
        }
        guard setEnabled(true) else { return .failed(lastError ?? PreviewFailure.noCalendars.message) }
        answerQuestion()
        return .enabled
    }

    func keepViewingOnly() {
        if enabled {
            setEnabled(false)
        } else {
            recordUserPreference()
            if SmartScheduleStore.shared.settings.writeBackEnabled != false {
                SmartScheduleStore.shared.settings.writeBackEnabled = false
            }
        }
        answerQuestion()
    }

    #if DEBUG
    static var samplePreview: BusyCopyPreview? {
        guard ProcessInfo.processInfo.arguments.contains("--onboarding-sample") else { return nil }
        let start = Calendar.current.startOfDay(for: Date())
        return BusyCopyPreview(
            destinations: [.init(id: "sample-work", title: "Work", creates: 12)],
            sources: ["Personal"], start: start,
            end: Calendar.current.date(byAdding: .day, value: 28, to: start))
    }
    #endif

    static let testCalendarTitles: Set<String> = [
        "Banana", "Banana (test)",
        "Daypart", "Daypart (test)",
        "Quarters", "Quarters (test)",
    ]

    private func targetCalendarIDs(excluding excludedCalendarIDs: Set<String>,
                                   includingShared includedShared: Set<String>,
                                   live: Bool? = nil) -> [String] {
        let candidates: [WriteBackDestinations.Calendar]
        #if DEBUG
        candidates = usesInjectedPreviewCalendars ? [] : GoogleCalendarService.shared.writeBackCandidates
        #else
        candidates = GoogleCalendarService.shared.writeBackCandidates
        #endif
        if !(live ?? goLive) {
            return candidates
                .filter { $0.titles.contains(where: Self.testCalendarTitles.contains) }
                .map(\.infoID)
        }
        return WriteBackDestinations.destinations(
            candidates, excludedIDs: excludedCalendarIDs,
            excludedIdentities: migratedExclusionIdentities, includedShared: includedShared,
            everyOwnCalendar: everyOwnCalendarStartsOn)
    }

    var everyOwnCalendarStartsOn: Bool {
        SmartScheduleStore.shared.settings.everyOwnCalendarStartsOn(alreadyCopying: enabled)
    }

    private var migratedExclusionIdentities: Set<WriteBackDestinations.Identity> {
        guard let data = defaults.data(forKey: DefaultsKey.excludedCalendarIdentities),
              let stored = try? JSONDecoder().decode(Set<CalendarIdentity>.self, from: data)
        else { return [] }
        return Set(stored.map {
            WriteBackDestinations.Identity(sourceTitle: $0.sourceTitle, calendarTitle: $0.calendarTitle)
        })
    }

    static func consumeLegacyExclusionIdentities(
        _ candidates: [WriteBackDestinations.Calendar],
        defaults: UserDefaults = .standard
    ) -> Set<String> {
        guard let data = defaults.data(forKey: DefaultsKey.excludedCalendarIdentities),
              let stored = try? JSONDecoder().decode(Set<CalendarIdentity>.self, from: data),
              !stored.isEmpty else { return [] }
        var matched = Set<String>()
        var remaining = Set<CalendarIdentity>()
        for identity in stored {
            let hits = WriteBackDestinations.excluded(
                candidates, ids: [],
                identities: [WriteBackDestinations.Identity(sourceTitle: identity.sourceTitle,
                                                            calendarTitle: identity.calendarTitle)])
            if hits.isEmpty { remaining.insert(identity) } else { matched.formUnion(hits) }
        }
        if remaining != stored, let encoded = try? JSONEncoder().encode(remaining) {
            defaults.set(encoded, forKey: DefaultsKey.excludedCalendarIdentities)
        }
        return matched
    }

    func consumeLegacyExclusionIdentities(_ candidates: [WriteBackDestinations.Calendar]) -> Set<String> {
        Self.consumeLegacyExclusionIdentities(candidates, defaults: defaults)
    }

    private func desiredBlocks(
        from occurrences: [Occurrence],
        destinations: [String],
        existingBusyIntervals: [CalendarBusyInterval]
    ) -> [DesiredBlock] {
        var byExactSlot: [String: DesiredBlock] = [:]
        let coverageByCalendar = Dictionary(grouping: existingBusyIntervals.filter {
            Self.variant.reusesCoverage(markerScheme: $0.appMarkerScheme, appItemID: $0.appItemID)
                || (Self.variant == .beta && $0.appMarkerScheme == CalendarWriteBackVariant.production.markerScheme)
        }, by: \.calendarID)

        for occurrence in occurrences {
            var isAuthoredWork = occurrence.isWritable && occurrence.writePolicy == .busy
            if !reserveTaskTime && occurrence.behavior == .task { isAuthoredWork = false }
            let isExternalMeeting = occurrence.source == .external
                && occurrence.behavior == .event
                && occurrence.hasScheduledTime
                && occurrence.meeting?.shouldMirrorBusyTime != false
            let isBlockedDay = occurrence.source == .external && occurrence.blocksWholeDay
            guard isAuthoredWork || isExternalMeeting || isBlockedDay else { continue }

            let sourceCalendarID = isExternalMeeting || isBlockedDay ? occurrence.meeting?.calendarID : nil
            let appItemID = isExternalMeeting || isBlockedDay
                ? externalMirrorID(for: occurrence)
                : WriteBackItemID.forOccurrence(id: occurrence.id, reminderID: occurrence.reminderID,
                                                reminderExternalID: occurrence.reminderExternalID)
            let end = occurrence.resolvedEnd
            guard end > occurrence.start else { continue }

            for calendarID in destinations {
                if calendarID == sourceCalendarID { continue }
                if isExternalMeeting || isBlockedDay, occurrence.meeting?.alsoOnCalendarIDs.contains(calendarID) == true { continue }
                if hasForeignCoverage(
                    start: occurrence.start,
                    end: end,
                    itemID: appItemID,
                    intervals: coverageByCalendar[calendarID] ?? []
                ) { continue }

                let keepsTaskTitle = isAuthoredWork && calendarID == liveCalendarID
                let block = DesiredBlock(
                    appItemID: appItemID,
                    calendarID: calendarID,
                    title: keepsTaskTitle ? occurrence.title : "Busy",
                    start: occurrence.start,
                    end: end,
                    isAllDay: isBlockedDay,
                    sourceCalendarID: sourceCalendarID,
                    sources: isExternalMeeting || isBlockedDay ? (occurrence.meeting?.copySources ?? []).sorted() : [],
                    travelInputs: isAuthoredWork ? Self.travelInputs(of: occurrence) : nil
                )
                let slotKey = [
                    calendarID,
                    String(occurrence.start.timeIntervalSinceReferenceDate.bitPattern),
                    String(end.timeIntervalSinceReferenceDate.bitPattern),
                ].joined(separator: "\u{1F}")
                if let existing = byExactSlot[slotKey] {
                    var kept = existing
                    if existing.title == "Busy", block.title != "Busy" {
                        kept = block
                    } else if existing.title == block.title,
                              block.appItemID < existing.appItemID {
                        kept = block
                    }
                    kept.sources = Array(Set(existing.sources).union(block.sources)).sorted()
                    byExactSlot[slotKey] = kept
                } else {
                    byExactSlot[slotKey] = block
                }
            }
        }
        return byExactSlot.values.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.ledgerKey < $1.ledgerKey
        }
    }

    private func hasForeignCoverage(
        start: Date,
        end: Date,
        itemID: AppItemID,
        intervals: [CalendarBusyInterval]
    ) -> Bool {
        let latestStart = start.addingTimeInterval(Self.coverageTolerance)
        let earliestEnd = end.addingTimeInterval(-Self.coverageTolerance)
        return intervals.contains { interval in
            guard interval.start <= latestStart, interval.end >= earliestEnd
            else { return false }
            if Self.variant != .beta
                || Self.variant.reusesCoverage(markerScheme: interval.appMarkerScheme, appItemID: interval.appItemID) {
                return true
            }
            return Self.variant.reusesExactProductionCoverage(markerScheme: interval.appMarkerScheme,
                                                               existingItemID: interval.appItemID, wantedItemID: itemID)
                && GoogleBusyBlocks.wholeSecond(interval.start) == GoogleBusyBlocks.wholeSecond(start)
                && GoogleBusyBlocks.wholeSecond(interval.end) == GoogleBusyBlocks.wholeSecond(end)
        }
    }

    private func externalMirrorID(for occurrence: Occurrence) -> AppItemID {
        GoogleBusyBlocks.mirrorID(title: occurrence.title, start: occurrence.start, end: occurrence.resolvedEnd)
    }

    private func ledgerKey(appItemID: AppItemID, calendarID: String) -> String {
        "\(appItemID)\u{1F}\(calendarID)"
    }

    nonisolated static let diagnosticArguments: Set<String> = ["--google-roundtrip", "--google-window", "--google-dump", "--google-sharing", "--snapshot-app-store",
                                                   "--adopt-legacy-blocks", "--google-sync", "--google-repeat", "--google-search",
                                                   "--mail-key-script", "--assistant-test", "--assistant-test-navigation", "--assistant-real-test"]
    nonisolated static var isDiagnosticLaunch: Bool {
        #if PI_DEVELOPMENT
        true
        #else
        !diagnosticArguments.isDisjoint(with: ProcessInfo.processInfo.arguments)
        #endif
    }

    var adoptionPermitsWriting: Bool {
        switch adoption {
        case .finished, .skipped: return true
        case .notStarted, .awaitingConfirmation, .running: return false
        }
    }

    private var legacyEntries: [(key: String, entry: LedgerEntry)] {
        ledger.filter { !GoogleCalendarIDs.isCalendarInfoID($0.value.calendarID) }
            .map { ($0.key, $0.value) }
            .sorted { $0.key < $1.key }
    }

    func skipLegacyAdoption() {
        defaults.removeObject(forKey: DefaultsKey.adoptionConfirmed)
        adoption = .skipped
        saveAdoptionState()
    }

    func confirmLegacyAdoption() async {
        guard case .awaitingConfirmation = adoption else { return }
        defaults.set(true, forKey: DefaultsKey.adoptionConfirmed)
        let report = await adoptLegacyBlocks(dryRun: false)
        defaults.set(GoogleCalendarService.shared.writeBackCandidates.map(\.infoID).sorted()
            .joined(separator: ","), forKey: DefaultsKey.adoptionCalendars)
        adoption = .finished(report)
        saveAdoptionState()
    }

    private func adoptLegacyBlocksIfNeeded() async {
        let google = GoogleCalendarService.shared
        let signature = google.writeBackCandidates.map(\.infoID).sorted().joined(separator: ",")
        if case .finished = adoption {
            guard !legacyEntries.isEmpty,
                  defaults.string(forKey: DefaultsKey.adoptionCalendars) != signature else { return }
            let report = await adoptLegacyBlocks(dryRun: false)
            guard report.errors.isEmpty else { adoption = .finished(report); return }
            defaults.set(signature, forKey: DefaultsKey.adoptionCalendars)
            adoption = .finished(report)
            saveAdoptionState()
            return
        }
        guard case .notStarted = adoption else { return }
        let pending = legacyEntries.count
        guard pending > 0 else {
            adoption = .finished(LegacyAdoptionReport())
            saveAdoptionState()
            return
        }
        if defaults.bool(forKey: DefaultsKey.adoptionConfirmed) {
            let report = await adoptLegacyBlocks(dryRun: false)
            guard report.errors.isEmpty else { adoption = .notStarted; return }
            defaults.set(signature, forKey: DefaultsKey.adoptionCalendars)
            adoption = .finished(report)
            saveAdoptionState()
            return
        }
        adoption = .running(done: 0, total: 0)
        let preview = await adoptLegacyBlocks(dryRun: true)
        guard preview.errors.isEmpty else { adoption = .notStarted; return }
        if LegacyAdoptionDecision.isNothingToConfirm(preview) {
            defaults.set(signature, forKey: DefaultsKey.adoptionCalendars)
            adoption = .finished(preview)
            saveAdoptionState()
            return
        }
        adoption = .awaitingConfirmation(preview)
    }

    func adoptLegacyBlocks(dryRun: Bool, foreignLedger: [LedgerEntry]? = nil) async -> LegacyAdoptionReport {
        var report = LegacyAdoptionReport()
        report.dryRun = dryRun
        let google = GoogleCalendarService.shared
        let read = await google.writableCalendarEvents()
        guard read.complete else {
            report.errors.append("Not every writable Google calendar could be read; try again when all accounts are connected")
            return report
        }
        let index = LegacyBlockMatcher.index(read.events)
        let entries: [(key: String?, entry: LedgerEntry)] = foreignLedger.map { entries in
            entries.filter { !GoogleCalendarIDs.isCalendarInfoID($0.calendarID) }.map { (nil, $0) }
        } ?? legacyEntries.map { ($0.key, $0.entry) }

        #if os(iOS)
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Busy block takeover")
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }
        #endif
        var toTag: [(key: String?, entry: LedgerEntry, calendarID: String, eventID: String)] = []
        for (key, entry) in entries {
            report.examined += 1
            switch LegacyBlockMatcher.match(eventKitIdentifier: entry.eventIdentifier, in: index,
                                            variant: Self.scheme) {
            case .notFound:
                report.notFoundInGoogle += 1
            case .unsafe:
                report.failedChecks += 1
            case .otherVariant:
                report.otherVariant += 1
            case .alreadyOurs(let raw, let eventID, let appItemID):
                report.alreadyAdopted += 1
                if !dryRun, let key {
                    let infoID = GoogleCalendarIDs.calendarInfoID(raw)
                    ledger[key] = nil
                    ledger[ledgerKey(appItemID: appItemID, calendarID: infoID)] =
                        LedgerEntry(appItemID: appItemID, eventIdentifier: eventID,
                                    calendarID: infoID, writtenHash: 0)
                }
            case .adopt(let raw, let eventID):
                if dryRun { report.adopted += 1 } else { toTag.append((key, entry, raw, eventID)) }
            }
        }
        guard !dryRun else {
            Log.writeBack.notice("[adopt] \(report.summary, privacy: .public)")
            return report
        }

        adoption = .running(done: 0, total: toTag.count)
        let batchSize = 8
        for batchStart in stride(from: 0, to: toTag.count, by: batchSize) {
            let batch = Array(toTag[batchStart..<min(batchStart + batchSize, toTag.count)])
            let tags = batch.map { item in
                Task { @MainActor in
                    try await google.tagAsOwnedBusyBlock(
                        calendarID: item.calendarID, eventID: item.eventID,
                        appItemID: item.entry.appItemID, variant: Self.scheme)
                }
            }
            for (item, tag) in zip(batch, tags) {
                do {
                    try await tag.value
                    report.adopted += 1
                    if let key = item.key {
                        let infoID = GoogleCalendarIDs.calendarInfoID(item.calendarID)
                        ledger[key] = nil
                        ledger[ledgerKey(appItemID: item.entry.appItemID, calendarID: infoID)] =
                            LedgerEntry(appItemID: item.entry.appItemID, eventIdentifier: item.eventID,
                                        calendarID: infoID, writtenHash: 0)
                    }
                } catch {
                    report.errors.append(error.localizedDescription)
                }
            }
            saveLedger()
            adoption = .running(done: min(batchStart + batchSize, toTag.count), total: toTag.count)
        }
        Log.writeBack.notice("[adopt] \(report.summary, privacy: .public)")
        return report
    }

    func recordAdoptionFinished(_ report: LegacyAdoptionReport) {
        defaults.set(true, forKey: DefaultsKey.adoptionConfirmed)
        defaults.set(GoogleCalendarService.shared.writeBackCandidates.map(\.infoID).sorted()
            .joined(separator: ","), forKey: DefaultsKey.adoptionCalendars)
        adoption = .finished(report)
        saveAdoptionState()
    }

    private func loadAdoptionState() -> AdoptionState {
        guard let data = defaults.data(forKey: DefaultsKey.adoption),
              let stored = try? JSONDecoder().decode(StoredAdoption.self, from: data)
        else { return .notStarted }
        return stored.skipped ? .skipped : .finished(stored.report)
    }

    private func saveAdoptionState() {
        let stored: StoredAdoption
        switch adoption {
        case .finished(let report): stored = StoredAdoption(skipped: false, report: report)
        case .skipped: stored = StoredAdoption(skipped: true, report: LegacyAdoptionReport())
        default: return
        }
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: DefaultsKey.adoption)
        }
    }

    private struct StoredAdoption: Codable {
        let skipped: Bool
        let report: LegacyAdoptionReport
    }

    private var ledgerURL: URL {
        AppSupport.directory.appending(path: "calendar-writeback-ledger.json")
    }

    private func loadLedger() {
        switch SnapshotLoader.load(from: ledgerURL, as: LossyArray<LedgerEntry>.self) {
        case .empty:
            break
        case let .loaded(lossy):
            if lossy.droppedCount > 0 {
                Self.log.error("calendar-writeback-ledger.json: dropped \(lossy.droppedCount, privacy: .public) corrupt entry/entries on load; everything else loaded normally")
            }
            ledger = Dictionary(lossy.elements.map {
                (ledgerKey(appItemID: $0.appItemID, calendarID: $0.calendarID), $0)
            }, uniquingKeysWith: { first, _ in first })
        case let .corrupt(error, quarantinedTo):
            if let quarantinedTo {
                Self.log.error("calendar-writeback-ledger.json failed to decode (\(String(describing: error), privacy: .public)); original preserved at \(quarantinedTo.lastPathComponent, privacy: .public). Starting empty.")
            } else {
                ledgerSaveIsUnsafe = true
                Self.log.fault("calendar-writeback-ledger.json failed to decode (\(String(describing: error), privacy: .public)) AND could not be quarantined — no backup exists. Refusing to save the ledger until this is resolved by hand.")
            }
        }
        ledgerDirty = false
    }

    private func saveLedger() {
        guard ledgerDirty else { return }
        guard !ledgerSaveIsUnsafe else {
            Self.log.fault("saveLedger() refused: no backup of a previously-corrupt calendar-writeback-ledger.json exists yet.")
            return
        }
        guard let data = try? JSONEncoder().encode(Array(ledger.values)) else { return }
        do {
            try data.write(to: ledgerURL, options: .atomic)
            ledgerDirty = false
        } catch {
        }
    }
}
