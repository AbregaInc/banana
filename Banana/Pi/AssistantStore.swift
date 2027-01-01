#if BANANA_AI
import Combine
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct AssistantMessage: Decodable, Identifiable, Equatable, ReportConversationMessage {
    var id: String
    var role: String
    var text: String
    var spokenText: String? = nil
    var requiresBodyAccess: Bool? = nil
    var agenda: AssistantAgenda? = nil
    var card: AssistantCard? = nil
    var actions: [AssistantAction]? = nil
    var canBranch: Bool? = nil

    static func currentReply(in messages: [Self]) -> Self? {
        AssistantTurn.currentReply(in: messages) { $0.agenda != nil || $0.card != nil }
    }
}

struct AssistantAgenda: Decodable, Equatable {
    struct Item: Decodable, Equatable {
        var title: String
        var start: String
        var end: String
        var kind: String
        var hasScheduledTime: Bool?
        var startTimeZone: String? = nil
        var endTimeZone: String? = nil
    }
    var date: String
    var timeZone: String
    var items: [Item]
    var hasMore: Bool
    var sampleData: Bool?
    var isComplete: Bool? = nil
    var coverageNote: String? = nil

    var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }
    var zoneLabel: String { zone.localizedName(for: .generic, locale: .current) ?? timeZone }
    var heading: String {
        let calendar = AssistantLocalDay.calendar(zone)
        guard let day = try? AssistantLocalDay.date(date, calendar: calendar) else { return date }
        let formatter = DateFormatter(); formatter.timeZone = zone
        formatter.dateStyle = .full; formatter.timeStyle = .none
        return formatter.string(from: day)
    }
    func sourceTime(_ instant: String, zoneID: String?) -> String? {
        guard let zoneID, let sourceZone = TimeZone(identifier: zoneID),
              let date = try? Date(instant, strategy: .iso8601) else { return nil }
        let formatter = DateFormatter()
        formatter.timeZone = sourceZone; formatter.dateStyle = .medium; formatter.timeStyle = .short
        return formatter.string(from: date) + " · " + zoneID
    }
    func time(_ item: Item, locale: Locale = .current) -> String {
        if item.kind == "allDay" { return "All day" }
        if item.hasScheduledTime == false { return "Any time" }
        guard let start = try? Date(item.start, strategy: .iso8601) else { return "Time unavailable" }
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.timeZone = zone
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        formatter.dateStyle = AssistantLocalDay.key(start, calendar: calendar) == date ? .none : .short
        formatter.timeStyle = .short
        let first = formatter.string(from: start)
        guard let end = try? Date(item.end, strategy: .iso8601), end > start else { return first }
        let crossesOffset = zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: end)
        formatter.dateStyle = AssistantLocalDay.key(end, calendar: calendar) == date ? .none : .short
        let last = formatter.string(from: end)
        return first + (crossesOffset ? " " + (zone.abbreviation(for: start) ?? "") : "")
            + " – " + last + (crossesOffset ? " " + (zone.abbreviation(for: end) ?? "") : "")
    }
}
struct AssistantConversation: Decodable, Identifiable, Equatable {
    var id: String
    var title: String
    var isBranch: Bool? = nil
}
struct AssistantAvailability: Decodable {
    var available: Bool
    var reason: String
    var contextWindow: Int
    var modelName: String?
}
private struct AssistantSnapshot: Decodable {
    var selected: String
    var conversations: [AssistantConversation]
    var messages: [AssistantMessage]
    var busy: Bool
    var hasEarlier: Bool
    var hasMoreConversations: Bool
    var availability: AssistantAvailability
    var usesPeer: Bool?
    var peerLockedLocal: Bool?
    var error: String?
    #if BANANA_MODULE_FOOD
    var surface: AssistantNutritionSurface?
    #endif
    var workspace: AssistantWorkspaceState?
    #if DEBUG
    var summaries: Int?
    #endif
}

@MainActor
final class AssistantStore: ObservableObject {
    static let shared = AssistantStore()
    @Published private(set) var conversations: [AssistantConversation] = []
    @Published private var messageHistory = AssistantMessageVisibility<AssistantMessage>([]) { _ in false }
    private(set) var messages: [AssistantMessage] {
        get { messageHistory.visible(bodyAllowed: ModuleStore.shared.fitnessEligible && FeatureAccessStore.fitnessAllowed) }
        set { messageHistory = AssistantMessageVisibility(newValue) { $0.requiresBodyAccess == true } }
    }
    @Published private(set) var selected: String? {
        didSet { if selected != oldValue { invalidateSpokenTurn() } }
    }
    @Published private(set) var busy = false
    @Published private(set) var sending = false
    @Published private(set) var changingConversation = false
    @Published private(set) var available = false
    @Published private(set) var loadingLocalModel = false
    @Published private(set) var checkingAvailability = true
    @Published private(set) var availabilityReason = "Checking Apple Intelligence…"
    @Published private(set) var hasEarlier = false
    @Published private(set) var hasMoreConversations = false
    @Published private(set) var workspace: AssistantWorkspaceState?
    let workspaceDrafts = AssistantWorkspaceDraftState()
    #if BANANA_MODULE_FOOD
    @Published private(set) var surface: AssistantNutritionSurface?
    #endif
    @Published private(set) var updatingSurface = false
    var hasSurface: Bool {
        #if BANANA_MODULE_FOOD
        surface != nil
        #else
        false
        #endif
    }
    @Published var error: String? {
        didSet { if error != nil, error != oldValue { invalidateSpokenTurn() } }
    }
    @Published private(set) var interruptedVoice: AssistantPendingInput.Interruption?
    @Published private(set) var savedNotes: [String: [SavedNote]] = [:]
    var isDiagnostic: Bool { diagnostic }
    #if DEBUG
    @Published private(set) var fixtureNoteCount = 0
    @Published private(set) var summaryCount = 0
    private(set) var verificationBackgrounds = 0
    private(set) var verificationActivations = 0
    private(set) var verificationResumedBackgrounds = 0
    private(set) var verificationClosedResources: [String: Int] = [:]
    #endif
    private var host: AppleRuntimeHost?
    private var active = false
    #if DEBUG
    private var inDesignPreview = false
    #endif
    private var started = false
    private var retryingInput = false
    private var transitions: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var diagnostic = false
    private var hostUsesLocalModel = false
    private var hostUsesFrontierModel = false
    private var hostLocalModelId: String? = nil
    private var hostMailAvailable = false
    private var hostWhatsAppAvailable = false
    private var hostFoodAvailable = false
    private var hostWorkoutsAvailable = false
    private var hostPodcastsAvailable = false
    private var refreshHostPending = false
    private var moduleObservation: AnyCancellable?
    private var syncMirror: [String: AssistantSyncedConversation] = [:]
    private var pendingCloudImports: [AssistantSyncedConversation] = []
    private var pendingCloudRemovals: Set<String> = []
    private var cloudRemovedSyncIDs: Set<String> = []
    private var syncTaskQueue: Task<Void, Never>?
    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    private var desktopModel: DesktopAssistantLink.Model?
    private var desktopRecipient: String?
    private var selectionUsesPeer = false
    private var hostAllowPeerMail = true
    private var lastSentPromptText: String?
    private var lastSentUsedPeer = false
    private var peerSyncInFlight = false
    @Published private(set) var peerLockedLocal = false
    @Published private(set) var desktopModelName: String?
    @Published private(set) var desktopRouteLabel: String?
    @Published private(set) var desktopUnavailableReason: String?
    @Published private(set) var failedPeerPrompt: String?
    @Published private(set) var checkingDesktopLink = false

    var isDesktopPaired: Bool { DesktopAssistantLink.shared.isPaired }
    var desktopHostName: String? { DesktopAssistantLink.shared.targetHost?.name }
    var usesDesktopPeer: Bool { selectionUsesPeer }
    var hasConnectedDesktopModel: Bool { desktopModel != nil }
    #endif
    var modelLocation: String {
        #if os(macOS)
        if !diagnostic, hostUsesLocalModel,
           let provider = MacLocalInference.shared.resolvedConfiguration()?.resolvedSubscriptionProvider {
            return provider.locationLabel
        }
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if selectionUsesPeer {
            if let desktopModel, let provider = SubscriptionCLIProvider.from(modelId: desktopModel.modelId) {
                return "\(provider.locationLabel) on your Mac"
            }
            return "On your Mac"
        }
        #endif
        return "On this \(DeviceRole.current.name)"
    }

    var modelIdentity: String {
        #if os(macOS)
        if !diagnostic, hostUsesLocalModel, let local = MacLocalInference.shared.resolvedConfiguration() { return "mac-local/\(local.modelId)" }
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if selectionUsesPeer, let desktopModel { return "desktop/\(desktopModel.modelId)" }
        #endif
        return diagnostic ? "faux/faux-1" : "apple-foundation/on-device"
    }
    #if os(iOS)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @Published private(set) var offline = AssistantOfflineLedger()
    @Published private(set) var rememberedOfflineChoice: AssistantOfflineChoice?
    private var offlineChoiceKey: String { diagnostic ? "assistant.test.offlineChoice" : AssistantOfflineChoice.defaultsKey }
    private var drainingOffline = false
    private var macWatch: Task<Void, Never>?
    #if DEBUG
    private let simulatedMacReachable: Bool? = AssistantStore.simulatedMacReachability(ProcessInfo.processInfo.arguments)
    #endif
    private var offlineURL: URL { directory.appending(path: "offline-requests.json") }
    #endif
    @Published private(set) var historyOwner: String? {
        didSet { if historyOwner != oldValue { invalidateSpokenTurn() } }
    }
    private let historyFiles: AssistantHistoryFiles
    private var historyGeneration: UInt64 = 0 {
        didSet { if historyGeneration != oldValue { invalidateSpokenTurn() } }
    }
    private(set) var spokenLifetime = AssistantSpokenLifetime()
    var spokenRevision: UInt64 { spokenLifetime.revision }
    private(set) var previewOrigin: AppleRuntimeHost.PreviewOrigin?

    private func invalidateSpokenTurn() {
        spokenLifetime.invalidate()
        clearSpokenPreview()
    }

    private func clearSpokenPreview() {
        previewOrigin = nil
        AssistantStreamingState.shared.clear()
    }

    func historyKey(_ key: String, owner: String?) -> String {
        diagnostic || AppSupport.isPiVerification ? key : historyFiles.key(key, for: owner)
    }
    private var directory: URL {
        if diagnostic { return AppSupport.directory.appending(path: "PiDiagnostics", directoryHint: .isDirectory) }
        return historyFiles.directory(for: AppSupport.isPiVerification ? nil : historyOwner)
    }
    private var pendingURL: URL { directory.appending(path: "pending-input.json") }
    private var fixtureDirectory: URL { AppSupport.directory.appending(path: "PiDiagnosticNotes", directoryHint: .isDirectory) }
    var legacyDraftKey: String {
        if AppSupport.isPiVerification { return "assistant.verification.draft" }
        return diagnostic ? "assistant.test.draft" : historyKey("assistant.draft", owner: historyOwner)
    }

    private var selectionKey: String {
        if AppSupport.isPiVerification { return "assistant.verification.selection" }
        return diagnostic ? "assistant.test.selection" : historyKey("assistant.selection", owner: historyOwner)
    }

    private init() {
        let defaults = UserDefaults.standard
        historyFiles = AssistantHistoryFiles(root: AppSupport.directory, defaults: defaults, previouslyBound: SpaceSyncLaunch.boundAccount)
        historyOwner = historyFiles.lastOwner
        #if DEBUG
        diagnostic = (ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-test-navigation"))
        if diagnostic && ProcessInfo.processInfo.arguments.contains("--assistant-reset") {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: fixtureDirectory)
            UserDefaults.standard.removeObject(forKey: selectionKey)
            AssistantHistoryFiles.eraseDrafts(legacyDraftKey, defaults: defaults)
            UserDefaults.standard.removeObject(forKey: Self.savedNotesKey(diagnostic: true))
            #if os(iOS)
            UserDefaults.standard.removeObject(forKey: offlineChoiceKey)
            #endif
        }
        #endif
        #if DEBUG
        if Self.isStoreCapture { injectStoreCaptureConversation() }
        #endif
        savedNotes = (UserDefaults.standard.dictionary(forKey: savedNotesKey) as? [String: [[String: String]]] ?? [:])
            .mapValues { $0.compactMap { SavedNote($0) } }
        loadSyncMirrorFromDisk()
        #if os(iOS)
        rememberedOfflineChoice = AssistantOfflineChoice.remembered(in: defaults, key: offlineChoiceKey)
        loadOfflineLedger()
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginBackgroundCleanup() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setActive(false) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endBackgroundCleanup()
                if self?.started == true { self?.setActive(true) }
                self?.watchForMac()
            }
        })
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        observers.append(NotificationCenter.default.addObserver(forName: DesktopAssistantLink.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.diagnostic else { return }
                self.watchForMac()
                guard self.started, self.active else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        #endif
        Task { @MainActor [weak self] in self?.watchForMac() }
        #elseif os(macOS)
        observers.append(NotificationCenter.default.addObserver(forName: MacLocalInference.memoryStopped,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active, self.hostUsesLocalModel else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: LocalModel.didBecomeReady,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active, !self.diagnostic, !self.hostUsesLocalModel else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: LocalModel.didRemoveModel,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active, !self.diagnostic, self.hostUsesLocalModel else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: LocalModel.didChangeSelection,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active, !self.diagnostic else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: MacSubscriptionInference.didChangeConfiguration,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active, !self.diagnostic else { return }
                self.refreshHostPending = true
                self.refreshHostIfIdle()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let host = self?.host { Task { await host.stop() } }
                MacLocalInference.shared.stop()
                MacSubscriptionInference.shared.stopAll()
            }
        })
        #endif
        moduleObservation = ModuleStore.shared.$choice.combineLatest(ModuleStore.shared.$fitnessEligible).map { _ in () }
            .merge(with: FeatureAccessStore.shared.$emailOffered.removeDuplicates().map { _ in () })
            .merge(with: FeatureAccessStore.shared.$whatsAppAvailable.removeDuplicates().map { _ in () })
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started, self.active, !self.diagnostic, self.host != nil else { return }
                    let availability = self.currentModuleAvailability
                    guard availability != (self.hostMailAvailable, self.hostWhatsAppAvailable, self.hostFoodAvailable, self.hostWorkoutsAvailable, self.hostPodcastsAvailable) else { return }
                    self.refreshHostPending = true
                    self.refreshHostIfIdle()
                }
            }
    }

    private var currentModuleAvailability: (mail: Bool, whatsApp: Bool, food: Bool, workouts: Bool, podcasts: Bool) {
        let whatsApp: Bool = {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            return FeatureAccessStore.shared.whatsAppAvailable
            #else
            return false
            #endif
        }()
        let food: Bool = {
            #if BANANA_MODULE_FOOD
            return ModuleStore.shared.fitnessEligible && FeatureAccessStore.fitnessAllowed
            #else
            return false
            #endif
        }()
        let workouts: Bool = {
            #if BANANA_MODULE_WORKOUTS
            return ModuleStore.shared.includes(.workouts)
            #else
            return false
            #endif
        }()
        let podcasts: Bool = {
            #if BANANA_MODULE_PODCASTS
            return ModuleStore.shared.includes(.podcasts)
            #else
            return false
            #endif
        }()
        return (ModuleStore.shared.includes(.email), whatsApp, food, workouts, podcasts)
    }

    private func executeToolRequest(_ request: String, generation: UInt64, clearStreaming: Bool = true) async throws -> String {
        if clearStreaming {
            AssistantStreamingState.shared.clear()
        }
        guard historyGeneration == generation else { throw AssistantFailure(message: "The assistant is unavailable.") }
        #if os(macOS)
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "run_sandbox",
           let args = value["arguments"] as? [String: Any] {
            let sandboxRequest = try AssistantSandboxRequest.parse(args)
            let result = try await MacSandboxRunner.shared.execute(
                sandboxRequest,
                stageMailAttachments: { specs, directory in
                    #if !BANANA_PUBLIC
                    try await AssistantWorkspace.stageMailAttachments(specs, into: directory)
                    #else
                    return []
                    #endif
                }
            )
            return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        }
        #endif
        #if !BANANA_PUBLIC
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           let name = value["name"] as? String, ["read_mail_thread", "read_mail_inbox", "read_mail_attachments"].contains(name),
           let args = value["arguments"] as? [String: Any] {
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            guard desktopModel == nil || value["deviceEvidenceOnly"] as? Bool == true || DesktopAssistantLink.shared.allowPeerMail else {
                throw AssistantFailure(message: "Select the on-device model to read an email thread.")
            }
            #endif
            switch name {
            case "read_mail_inbox":
                return try await AssistantWorkspace.readMailInbox(args)
            case "read_mail_attachments":
                return try await AssistantWorkspace.readMailAttachments(args, frontier: hostUsesFrontierModel)
            default:
                return try await AssistantWorkspace.readMailThread(args)
            }
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "check_calendar_interval", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.checkCalendarInterval(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "find_free_time", let args = value["arguments"] as? [String: Any] {
            #if DEBUG && BANANA_MODULE_NOTES
            if diagnostic && SmartScheduleStore.isStoreCapture {
                return try AssistantFixtureTools.execute(request, directory: fixtureDirectory)
            }
            #endif
            return try await AssistantCapabilities.freeTime(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "list_calendar_events", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.listCalendarEvents(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "search_contacts", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.searchContacts(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_booking_link", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readBookingLink(args)
        }
        #if !BANANA_PUBLIC
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_personal_context", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readPersonalContext(args)
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_workouts", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readWorkouts(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_sleep_health", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readSleepHealth(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "list_tasks", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.listTasks(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_routines", let args = value["arguments"] as? [String: Any] {
            return try AssistantCapabilities.readRoutines(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_weather", let args = value["arguments"] as? [String: Any] {
            return try AssistantCapabilities.readWeather(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_podcasts", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readPodcasts(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_podcast_transcript" {
            let args = value["arguments"] as? [String: Any] ?? [:]
            return try await AssistantCapabilities.readPodcastTranscript(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "control_podcast", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.controlPodcast(args)
        }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           let name = value["name"] as? String, ["read_whatsapp_chats", "read_whatsapp_messages"].contains(name),
           let args = value["arguments"] as? [String: Any] {
            if name == "read_whatsapp_chats" {
                return try await AssistantCapabilities.readWhatsAppChats(args)
            }
            return try await AssistantCapabilities.readWhatsAppMessages(args)
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_taken", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readTaken(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_alarms", let args = value["arguments"] as? [String: Any] {
            return try AssistantCapabilities.readAlarms(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_travel", let args = value["arguments"] as? [String: Any] {
            return try AssistantCapabilities.readTravel(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_morning_briefing", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.readMorningBriefing(args)
        }
        #if !BANANA_PUBLIC
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "save_personal_preference", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.savePersonalPreference(args)
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "fetch_url", let args = value["arguments"] as? [String: Any] {
            return try await AssistantCapabilities.fetchURL(args)
        }
        #if BANANA_MODULE_FOOD
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "read_nutrients", let args = value["arguments"] as? [String: Any] {
            await WellnessStore.shared.whenLoaded()
            return try await AssistantNutrition.readNutrients(args)
        }
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "nutrition_view", let args = value["arguments"] as? [String: Any] {
            await WellnessStore.shared.whenLoaded()
            #if DEBUG
            if AppSupport.isPiUITest && WellnessStore.shared.meals.isEmpty { WellnessStore.shared.injectPreviewData() }
            #endif
            return try AssistantNutrition.validateRequest(args)
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
           value["name"] as? String == "app_workspace", let args = value["arguments"] as? [String: Any],
           let operation = value["operationId"] as? String {
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            let draftKind = args["kind"] as? String
            let draftMode = (args["mode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isReplyOrForwardDraft = draftKind == "mailDraft" && ((draftMode != nil && draftMode != "new" && draftMode != "compose") || args["selectionKey"] != nil || args["query"] != nil || args["sender"] != nil)
            let needsDeviceMailEvidence = draftKind == "mailTriage" || isReplyOrForwardDraft
            if needsDeviceMailEvidence {
                guard desktopModel == nil || value["deviceEvidenceOnly"] as? Bool == true || DesktopAssistantLink.shared.allowPeerMail else {
                    throw AssistantFailure(message: "Select the on-device model to read an email thread.")
                }
            }
            #endif
            #if !BANANA_PUBLIC
            if args["kind"] as? String == "search", args["section"] as? String == AppSection.mail.rawValue {
                let action = try await AssistantWorkspace.searchMail(args, operation: operation)
                return String(decoding: try JSONEncoder().encode(action), as: UTF8.self)
            }
            #endif
            #if BANANA_MODULE_FOOD
            await WellnessStore.shared.whenLoaded()
            #if DEBUG
            if AppSupport.isPiUITest && WellnessStore.shared.meals.isEmpty { WellnessStore.shared.injectPreviewData() }
            #endif
            #endif
            let action = try await AssistantWorkspace.prepare(args, operation: operation)
            return String(decoding: try JSONEncoder().encode(action), as: UTF8.self)
        }
        #if DEBUG && BANANA_MODULE_NOTES
        if diagnostic {
            let result = try AssistantFixtureTools.execute(request, directory: fixtureDirectory)
            updateFixtureCount()
            if historyGeneration == generation { recordSavedNote(request) }
            return result
        }
        #endif
        if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any], value["name"] as? String == "day_plan" {
            await OccurrenceStore.shared.recomputeIfStale(reason: "assistant day plan")
        }
        let result = try await AssistantCapabilities.execute(request)
        if historyGeneration == generation { recordSavedNote(request) }
        return result
    }

    private enum Backend {
        case foundation
        #if os(macOS)
        case local
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        case peer
        #endif
    }

    private func generate(
        _ raw: String, using backend: Backend, generation: UInt64, origin: AppleRuntimeHost.PreviewOrigin?
    ) async throws -> String {
        guard generation == historyGeneration else { throw CancellationError() }
        let revision = spokenRevision
        let stream = AssistantStreamingState.shared
        let canPublish: @MainActor () -> Bool = { [weak self] in
            guard let self, let origin, self.spokenRevision == revision, self.busy, self.error == nil, !Task.isCancelled,
                  origin.matches(conversation: self.selected, input: self.messages.last(where: { $0.role == "user" })?.id)
            else { return false }
            if self.previewOrigin !== origin {
                stream.clear()
                self.previewOrigin = origin
            }
            return true
        }
        let emitDelta: @MainActor (String) -> Void = { text in
            guard canPublish() else { return }
            stream.update(text: text, for: origin?.conversation)
        }
        defer {
            if let origin, previewOrigin === origin {
                previewOrigin = nil
                stream.clear()
            }
        }
        switch backend {
        case .foundation:
            return try await AppleFoundationModel.generate(raw, onTextDelta: emitDelta)
        #if os(macOS)
        case .local:
            let emitStatus: @MainActor (String) -> Void = { status in
                guard canPublish() else { return }
                stream.updateStatus(status.isEmpty ? nil : status, for: origin?.conversation)
            }
            let mcpExecutor: BananaLocalMCPServer.ToolExecutor = { [weak self] name, arguments in
                let payloadData = try JSONSerialization.data(withJSONObject: [
                    "name": name,
                    "arguments": arguments,
                ])
                let payloadJSON = String(decoding: payloadData, as: UTF8.self)
                return try await MainActor.run { [weak self] in
                    guard let self else { throw AssistantFailure(message: "The assistant is unavailable.") }
                    return self
                }.executeToolRequest(payloadJSON, generation: generation, clearStreaming: false)
            }
            return try await MacLocalInference.shared.generate(
                raw,
                onTextDelta: emitDelta,
                onStatus: emitStatus,
                mcpToolExecutor: mcpExecutor
            )
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        case .peer:
            return try await generateWithDesktopPeer(raw, emitStatus: { status in
                guard canPublish() else { return }
                stream.updateStatus(status.isEmpty ? nil : status, for: origin?.conversation)
            }, emitDelta: emitDelta)
        #endif
        }
    }

    private func handler(_ backend: Backend, generation: UInt64) -> AppleRuntimeHost.ModelHandler {
        { [weak self] raw, origin in
            guard let self else { throw AssistantFailure(message: "The assistant is unavailable.") }
            return try await self.generate(raw, using: backend, generation: generation, origin: origin)
        }
    }

    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    private func generateWithDesktopPeer(
        _ raw: String,
        emitStatus: @escaping @MainActor (String) -> Void,
        emitDelta: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        if let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
           input["backend"] as? String == "mac-local" {
            do {
                return try await DesktopAssistantLink.shared.generate(raw, onStatus: emitStatus, onTextDelta: emitDelta)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if lastSentUsedPeer, let prompt = lastSentPromptText {
                    failedPeerPrompt = prompt
                }
                throw AssistantFailure(message: error.localizedDescription)
            }
        }
        return try await AppleFoundationModel.generate(raw, onTextDelta: emitDelta)
    }
    #endif

    private func makeHost() async throws -> AppleRuntimeHost {
        let generation = historyGeneration
        let availability = currentModuleAvailability
        hostMailAvailable = availability.mail
        hostWhatsAppAvailable = availability.whatsApp
        hostFoodAvailable = availability.food
        hostWorkoutsAvailable = availability.workouts
        hostPodcastsAvailable = availability.podcasts
        var configuration: [String: Any] = [
            "testModel": diagnostic,
            "mailAvailable": availability.mail,
            "whatsAppAvailable": availability.whatsApp,
            "foodAvailable": availability.food,
            "workoutsAvailable": availability.workouts,
            "podcastsAvailable": availability.podcasts,
        ]
        #if !BANANA_PUBLIC
        configuration["personalContextAvailable"] = true
        if !diagnostic,
           let cachedProfile = PersonalContextStore.shared.load(account: AssistantCapabilities.activePersonalContextAccount() ?? "local") {
            configuration["personalContextPrompt"] = cachedProfile.promptGuidance(compact: true)
        }
        #endif
        var modelHandler: AppleRuntimeHost.ModelHandler?
        var modelStatusHandler: AppleRuntimeHost.ModelStatusHandler?
        #if os(macOS)
        hostUsesLocalModel = false
        hostUsesFrontierModel = false
        hostLocalModelId = nil
        if !diagnostic {
            LocalModel.shared.refreshStatus()
            if let local = MacLocalInference.shared.resolvedConfiguration(), MacLocalInference.shared.memoryAllows(local) {
                configuration["localModel"] = local.agent
                configuration["sandboxAvailable"] = MacSandboxRunner.isSupportedOnThisMac
                hostUsesLocalModel = true
                hostUsesFrontierModel = local.isSubscription
                hostLocalModelId = local.modelId
                if AppSupport.isPiVerification { configuration["compactionKeepRecentTokens"] = 0 }
                modelHandler = handler(.local, generation: generation)
                _ = MacLocalInference.shared.status
                modelStatusHandler = { MacLocalInference.shared.statusSnapshot }
            } else {
                modelHandler = handler(.foundation, generation: generation)
            }
        }
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        configuration["pairingSupported"] = true
        let allowPeerMail = DesktopAssistantLink.shared.allowPeerMail
        configuration["peerMailAllowed"] = allowPeerMail
        hostAllowPeerMail = allowPeerMail
        if let desktopModel, let desktopRecipient {
            configuration["localModel"] = desktopModel.agent
            configuration["pairedRecipient"] = desktopRecipient
            configuration["deviceModelStatus"] = AppleFoundationModel.availability()
            modelHandler = handler(.peer, generation: generation)
            modelStatusHandler = { desktopModel.status }
        } else if !diagnostic {
            modelHandler = handler(.foundation, generation: generation)
        }
        #endif
        let config = String(decoding: try JSONSerialization.data(withJSONObject: configuration), as: UTF8.self)
        guard let bootstrap = Bundle.main.url(forResource: "pi-bootstrap", withExtension: "js"),
              let agent = Bundle.main.url(forResource: "pi-agent", withExtension: "js") else {
            throw AssistantFailure(message: "The assistant resources are missing from this build.")
        }
        let host = AppleRuntimeHost(
            databasePath: directory.appending(path: "agent.sqlite").path(percentEncoded: false),
            toolHandler: { [weak self] request in
                guard let self else { throw AssistantFailure(message: "The assistant is unavailable.") }
                return try await self.executeToolRequest(request, generation: generation)
            },
            modelHandler: modelHandler,
            modelStatusHandler: modelStatusHandler,
            eventHandler: { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.historyGeneration == generation else { return }
                    self.receive(event)
                }
            },
            completion: { [weak self] message, passed in
                guard !passed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.historyGeneration == generation else { return }
                    self.error = message
                }
            }
        )
        try await host.load(bootstrap: bootstrap, script: agent, nativeAgentConfiguration: config)
        return host
    }

    private func makeSyncHost() async throws -> AppleRuntimeHost {
        let configuration: [String: Any] = [
            "testModel": diagnostic,
            "mailAvailable": false,
            "workoutsAvailable": false,
            "podcastsAvailable": false,
        ]
        let config = String(decoding: try JSONSerialization.data(withJSONObject: configuration), as: UTF8.self)
        guard let bootstrap = Bundle.main.url(forResource: "pi-bootstrap", withExtension: "js"),
              let agent = Bundle.main.url(forResource: "pi-agent", withExtension: "js") else {
            throw AssistantFailure(message: "The assistant resources are missing from this build.")
        }
        let host = AppleRuntimeHost(databasePath: directory.appending(path: "agent.sqlite").path(percentEncoded: false)) { _, _ in }
        try await host.load(bootstrap: bootstrap, script: agent, nativeAgentConfiguration: config)
        return host
    }

    private func refreshHostIfIdle() {
        guard refreshHostPending, active, !busy, !sending, !changingConversation, !retryingInput,
              !FileManager.default.fileExists(atPath: pendingURL.path(percentEncoded: false)) else { return }
        guard let host else {
            refreshHostPending = false
            setActive(true)
            return
        }
        let generation = historyGeneration
        Task { @MainActor [weak self] in
            guard let self, self.historyGeneration == generation,
                  self.refreshHostPending, self.active, !self.busy, !self.sending, !self.changingConversation, !self.retryingInput,
                  !(await host.hasPendingRequests),
                  !FileManager.default.fileExists(atPath: self.pendingURL.path(percentEncoded: false)) else { return }
            self.refreshHostPending = false
            self.setActive(true)
        }
    }

    func activate() { started = true; setActive(true) }

    private func setActive(_ value: Bool) {
        #if DEBUG
        if Self.isStoreCapture || inDesignPreview { return }
        #endif
        let previous = transitions, generation = historyGeneration
        transitions = Task { [weak self] in
            await previous?.value
            guard let self, self.historyGeneration == generation, !Task.isCancelled else { return }
            let checking = value && !self.available
            if checking && !self.checkingAvailability { self.checkingAvailability = true }
            defer {
                if checking && self.historyGeneration == generation { self.checkingAvailability = false }
            }
            do {
                if value {
                    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if !self.diagnostic && !self.busy && !self.sending {
                        let link = DesktopAssistantLink.shared
                        let shouldProbe = link.isPaired
                        if shouldProbe && !self.checkingDesktopLink { self.checkingDesktopLink = true }
                        defer {
                            if shouldProbe && self.historyGeneration == generation { self.checkingDesktopLink = false }
                        }
                        let model = shouldProbe ? await link.model() : nil
                        guard self.historyGeneration == generation else { return }
                        let recipient = model == nil ? nil : link.recipient
                        let allowMail = link.allowPeerMail
                        self.desktopModelName = model?.name
                        self.desktopRouteLabel = model == nil ? nil : link.lastConnectedRoute?.rawValue
                        self.desktopUnavailableReason = model == nil ? link.lastModelError : nil
                        if !self.busy && !self.sending
                            && (model != self.desktopModel || recipient != self.desktopRecipient || allowMail != self.hostAllowPeerMail) {
                            await self.host?.stop()
                            self.host = nil
                            self.desktopModel = model
                            self.desktopRecipient = recipient
                        }
                    }
                    #endif
                    #if os(macOS)
                    if !self.diagnostic {
                        LocalModel.shared.refreshStatus()
                        let inference = MacLocalInference.shared
                        let resolved = inference.resolvedConfiguration()
                        var local = resolved.map(inference.memoryAllows) ?? false
                        if local {
                            self.loadingLocalModel = true
                            self.availabilityReason = "Loading local model on this Mac…"
                            defer { self.loadingLocalModel = false }
                            do { try await inference.startIfConfigured() }
                            catch is MacLocalInference.MemoryUnavailable { local = false }
                            guard self.historyGeneration == generation else { return }
                        }
                        let targetModelId = local ? resolved?.modelId : nil
                        if let host = self.host, local != self.hostUsesLocalModel || targetModelId != self.hostLocalModelId {
                            let pending = await host.hasPendingRequests
                            guard self.historyGeneration == generation, !Task.isCancelled, self.host === host else { return }
                            if self.busy || self.sending || self.retryingInput || pending {
                                self.refreshHostPending = true
                            } else {
                                self.refreshHostPending = false
                                await host.stop(); self.host = nil
                            }
                        }
                    }
                    #endif
                    guard self.historyGeneration == generation, !Task.isCancelled else { return }
                    if let host = self.host, !self.diagnostic,
                       self.currentModuleAvailability != (self.hostMailAvailable, self.hostWhatsAppAvailable, self.hostFoodAvailable, self.hostWorkoutsAvailable, self.hostPodcastsAvailable) {
                        let pending = await host.hasPendingRequests
                        guard self.historyGeneration == generation, !Task.isCancelled, self.host === host else { return }
                        if self.busy || self.sending || self.retryingInput || pending {
                            self.refreshHostPending = true
                        } else {
                            self.refreshHostPending = false
                            await host.stop(); self.host = nil
                        }
                    }
                    if let existing = self.host, await existing.isStopped {
                        await existing.stop()
                        self.host = nil
                    }
                    if self.host == nil {
                        let created = try await self.makeHost()
                        guard self.historyGeneration == generation, !Task.isCancelled else {
                            await created.stop()
                            return
                        }
                        self.host = created
                    }
                    self.active = true
                    _ = try await self.call("activate", ["selected": self.selected ?? UserDefaults.standard.string(forKey: self.selectionKey) ?? ""])
                    guard self.historyGeneration == generation else { return }
                    try await self.retryPendingInput()
                    if let liveHost = self.host {
                        await self.applyPendingCloudSync(to: liveHost)
                    }
                    #if os(iOS)
                    self.drainOfflineQueue()
                    #endif
                    #if DEBUG
                    self.verificationActivations += 1
                    self.verificationResumedBackgrounds = self.verificationBackgrounds
                    self.writeVerificationState()
                    #endif
                    if !self.diagnostic {
                        Task { [weak self] in
                            await self?.postActivateSync()
                        }
                        #if !BANANA_PUBLIC
                        Task {
                            await AssistantCapabilities.refreshPersonalContextIfNeeded()
                            #if BANANA_FEATURE_VOICE
                            await PersonalVocabularyRefresher.shared.refreshIfNeeded()
                            #endif
                        }
                        #endif
                    }
                } else {
                    AssistantStreamingState.shared.clear()
                    self.active = false
                    if let host = self.host { _ = try await host.request("deactivate") }
                    guard self.historyGeneration == generation else { return }
                    #if DEBUG
                    self.verificationBackgrounds += 1
                    let closedResources = await self.host?.resources ?? [:]
                    self.verificationClosedResources = closedResources
                    self.writeVerificationState(resources: closedResources)
                    #endif
                    #if os(iOS)
                    self.endBackgroundCleanup()
                    #endif
                }
            } catch {
                guard self.historyGeneration == generation else { return }
                self.error = Self.message(error)
                if value {
                    self.available = false
                    self.availabilityReason = Self.message(error)
                }
                #if os(iOS)
                if !value { self.endBackgroundCleanup() }
                #endif
            }
        }
    }

    private func receive(_ raw: String) {
        guard let data = raw.data(using: .utf8) else { return }
        if let state = try? JSONDecoder().decode(AssistantSnapshot.self, from: data) {
            let wasBusy = busy
            if !state.busy { AssistantStreamingState.shared.clear() }
            conversations = state.conversations; messages = state.messages; selected = state.selected
            #if BANANA_MODULE_FOOD
            surface = state.surface
            #endif
            workspace = state.workspace
            workspaceDrafts.sync(with: state.workspace)
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            selectionUsesPeer = state.usesPeer == true
            peerLockedLocal = state.peerLockedLocal == true
            if let _ = state.error {
                if lastSentUsedPeer, let prompt = lastSentPromptText {
                    failedPeerPrompt = prompt
                }
                lastSentUsedPeer = false
            } else if !state.busy {
                failedPeerPrompt = nil
                lastSentPromptText = nil
                lastSentUsedPeer = false
            }
            #endif
            busy = state.busy; available = state.availability.available
            modelName = state.availability.modelName
            if state.availability.available {
                let location = modelLocation
                availabilityReason = state.availability.modelName.map { "\($0) · \(location)" } ?? location
            } else if state.availability.modelName != nil {
                availabilityReason = state.availability.reason
            } else if state.availability.reason == "requiresOS27" {
                #if os(iOS)
                availabilityReason = "Assistant requires iOS or iPadOS 27 or later."
                #else
                availabilityReason = "Assistant requires macOS 27 or later."
                #endif
            } else if state.availability.reason.contains("appleIntelligenceNotEnabled") {
                availabilityReason = "Enable Apple Intelligence in system settings to use Assistant."
            } else if state.availability.reason.contains("deviceNotEligible") {
                availabilityReason = "This device doesn’t support Apple Intelligence."
            } else if state.availability.reason.contains("modelNotReady") {
                availabilityReason = "Apple Intelligence is still preparing its on-device model. Try again when it’s ready."
            } else {
                availabilityReason = "The on-device model is unavailable. Check Apple Intelligence in system settings."
            }
            hasEarlier = state.hasEarlier; hasMoreConversations = state.hasMoreConversations
            if let message = state.error { error = message }
            UserDefaults.standard.set(state.selected, forKey: selectionKey)
            #if DEBUG
            if diagnostic { updateFixtureCount() }
            if summaryCount != state.summaries ?? 0 { summaryCount = state.summaries ?? 0 }
            writeVerificationState()
            #endif
            refreshHostIfIdle()
            if wasBusy && !state.busy && !diagnostic {
                Task { [weak self] in
                    await self?.postTurnSync()
                }
            }
            if active, !busy, !retryingInput, FileManager.default.fileExists(atPath: pendingURL.path(percentEncoded: false)) {
                Task { [weak self] in try? await self?.retryPendingInput() }
            }
            #if os(iOS)
            if !busy {
                settleOfflineAnswers()
                drainOfflineQueue()
            }
            #endif
        } else if let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let message = state["error"] as? String {
            error = message
        }
    }

    private func call(_ operation: String, _ payload: [String: Any] = [:]) async throws -> String {
        guard let host else { throw AssistantFailure(message: "The assistant is not ready yet.") }
        #if BANANA_MODULE_FOOD
        var payload = payload
        if operation == "send", let selected, payload["conversationId"] as? String == selected,
           let surface, surface.hasMealReview, FeatureAccessStore.fitnessAllowed,
           case .saved(let meal) = surface.mealReview(in: WellnessStore.shared.meals) {
            payload["savedMealReview"] = ["id": meal.id.uuidString, "revision": surface.revision] as [String: Any]
        }
        #endif
        let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        defer { refreshHostIfIdle() }
        return try await host.request(operation, payload: json)
    }

    func send(_ text: String, requestID: String = UUID().uuidString) async -> Bool {
        await submit(text, requestID: requestID, spoken: false) == .accepted
    }

    func sendSpoken(_ text: String) async -> (outcome: AssistantSubmission, input: String?) {
        let revision = spokenRevision
        var input: String?
        let result = await submit(text, requestID: UUID().uuidString, spoken: true) { input = $0 }
        if result == .accepted, let input { spokenLifetime.admit(input, for: revision) }
        return (result, input)
    }

    private func submit(_ text: String, requestID: String, spoken: Bool,
                        admitted: (String) -> Void = { _ in }) async -> AssistantSubmission {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blocked }
        let started = ContinuousClock.now
        var outcome = "blocked"
        defer {
            if !diagnostic {
                PerformanceTelemetry.shared.timed(.assistantSubmit, since: started, outcome: Task.isCancelled ? "cancelled" : outcome)
            }
        }
        guard active, available, !sending, !retryingInput, !busy, !changingConversation, let selected else {
            outcome = available ? "blocked" : "unavailable"
            return .blocked
        }
        guard !workspaceDrafts.hasPendingEdits else {
            error = "Save or discard your edits before starting another request."
            return .blocked
        }
        let generation = historyGeneration
        sending = true; error = nil
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        lastSentPromptText = spoken ? nil : trimmed
        lastSentUsedPeer = !spoken && selectionUsesPeer
        failedPeerPrompt = nil
        #endif
        defer { if historyGeneration == generation { sending = false; refreshHostIfIdle() } }
        do {
            if FileManager.default.fileExists(atPath: pendingURL.path(percentEncoded: false)) {
                if !spoken { try await retryPendingInput() }
                return .blocked
            }
            if spoken {
                try Task.checkCancellation()
                let savedActionIDs = liveSavedWorkspaceActionIDs()
                let raw = try await call("send", [
                    "conversationId": selected,
                    "text": trimmed,
                    "requestId": requestID,
                    "spoken": true,
                    "savedActionIds": savedActionIDs,
                ])
                try Task.checkCancellation()
                guard historyGeneration == generation, self.selected == selected else { throw CancellationError() }
                var messageID: String?
                let receipt = try AssistantSubmission.spokenReceipt(raw) { messageID = $0 }
                if receipt == .accepted {
                    guard let messageID else { return .blocked }
                    admitted(messageID)
                }
                outcome = receipt == .review ? "reviewRequired" : "accepted"
                return receipt
            }
            let input = AssistantPendingInput(conversation: selected, text: trimmed, requestId: requestID, spoken: nil)
            try JSONEncoder().encode(input).write(to: pendingURL, options: .atomic)
            try await retryPendingInput()
            outcome = historyGeneration == generation ? "accepted" : "cancelled"
            return historyGeneration == generation ? .accepted : .blocked
        } catch {
            outcome = error is CancellationError ? "cancelled" : "failure"
            if historyGeneration == generation, !Task.isCancelled, !(error is CancellationError) { self.error = Self.message(error) }
            return .blocked
        }
    }

    func discardInterruptedVoice(_ pending: AssistantPendingInput.Interruption) {
        guard interruptedVoice == pending else { return }
        interruptedVoice = nil
        do { try pending.discard(at: pendingURL) }
        catch { self.error = Self.message(error) }
        refreshHostIfIdle()
    }

    private func retryPendingInput() async throws {
        guard active, !retryingInput, interruptedVoice == nil, FileManager.default.fileExists(atPath: pendingURL.path(percentEncoded: false)) else { return }
        retryingInput = true
        let url = pendingURL, generation = historyGeneration
        defer { if historyGeneration == generation { retryingInput = false; refreshHostIfIdle() } }
        let input = try AssistantPendingInput.load(at: url)
        if let interrupted = input.interruption {
            interruptedVoice = interrupted
            return
        }
        _ = try await call("select", ["id": input.conversation])
        guard historyGeneration == generation else { throw CancellationError() }
        let savedActionIDs = liveSavedWorkspaceActionIDs()
        _ = try await call("send", [
            "conversationId": input.conversation,
            "text": input.text,
            "requestId": input.requestId,
            "savedActionIds": savedActionIDs,
        ])
        guard historyGeneration == generation else { throw CancellationError() }
        try FileManager.default.removeItem(at: url)
    }

    private(set) var modelName: String?

    struct SavedNote: Equatable {
        let id: UUID, text: String
        init(id: UUID, text: String) { self.id = id; self.text = text }
        init?(_ raw: [String: String]) {
            guard let id = raw["id"].flatMap(UUID.init(uuidString:)), let text = raw["text"] else { return nil }
            self.init(id: id, text: text)
        }
    }

    private static func savedNotesKey(diagnostic: Bool) -> String {
        diagnostic ? "assistant.test.savedNotes" : "assistant.savedNotes"
    }
    private var savedNotesKey: String {
        #if DEBUG
        if diagnostic { return Self.savedNotesKey(diagnostic: true) }
        #endif
        return historyKey(Self.savedNotesKey(diagnostic: false), owner: historyOwner)
    }

    private func recordSavedNote(_ request: String) {
        guard let value = try? JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
              value["name"] as? String == "create_note", let selected,
              let id = (value["operationId"] as? String).flatMap(UUID.init(uuidString:)),
              let text = (value["arguments"] as? [String: Any])?["text"] as? String else { return }
        var list = savedNotes[selected] ?? []
        guard !list.contains(where: { $0.id == id }) else { return }
        list.append(SavedNote(id: id, text: text))
        savedNotes[selected] = list
        UserDefaults.standard.set(savedNotes.mapValues { $0.map { ["id": $0.id.uuidString, "text": $0.text] } }, forKey: savedNotesKey)
    }

    func savedNote(forNoteStepFromNewest index: Int) -> SavedNote? {
        guard let selected, let list = savedNotes[selected], index < list.count else { return nil }
        return list[list.count - 1 - index]
    }

    @discardableResult
    func newConversation() async -> Bool { await changeConversation("new") }

    func branchConversation(from messageID: String) async -> Bool {
        guard let selected else { return false }
        return await changeConversation("branchReply", ["conversationId": selected, "messageId": messageID])
    }

    private func changeConversation(_ operation: String, _ payload: [String: Any] = [:]) async -> Bool {
        guard !changingConversation, !sending, !retryingInput, !busy else { return false }
        let generation = historyGeneration
        changingConversation = true
        error = nil
        AssistantStreamingState.shared.clear()
        defer {
            if historyGeneration == generation {
                changingConversation = false
                refreshHostIfIdle()
            }
        }
        do {
            _ = try await call(operation, payload)
            return historyGeneration == generation
        } catch {
            if historyGeneration == generation { self.error = Self.message(error) }
            return false
        }
    }

    func select(_ id: String) async {
        guard !changingConversation, !retryingInput, !sending else { return }
        if selected != id { invalidateSpokenTurn() }
        await perform("select", ["id": id])
    }
    func stop() async { invalidateSpokenTurn(); await perform("stop") }

    func interruptSpokenReply(in session: UInt64) {
        let current = messages.last(where: { $0.role == "user" })?.id
        let input = spokenLifetime.admittedInput
        guard spokenLifetime.interrupt(in: session, currentInput: current) != nil else { return }
        clearSpokenPreview()
        guard busy, let input, !sending, !retryingInput, !changingConversation else { return }
        let generation = historyGeneration
        sending = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                if historyGeneration == generation {
                    sending = false
                    refreshHostIfIdle()
                    #if os(iOS)
                    drainOfflineQueue()
                    #endif
                }
            }
            let latest = messages.last(where: { $0.role == "user" })?.id
            guard historyGeneration == generation, busy, !retryingInput, !changingConversation,
                  spokenLifetime.canStop(input, in: session, currentInput: latest) else { return }
            await perform("stop")
        }
    }
    func loadEarlier() async { await perform("earlier") }
    func loadMoreConversations() async { await perform("moreConversations") }
    func compact() async { await perform("compact") }
    #if BANANA_MODULE_FOOD
    func updateSurface(_ patch: [String: Any], from displayed: AssistantNutritionSurface? = nil) async {
        guard active, !updatingSurface, let selected else { return }
        if let displayed, displayed != surface {
            error = "The chart changed. Try again."
            return
        }
        updatingSurface = true
        defer { updatingSurface = false }
        var patch = patch
        patch["revision"] = surface?.revision ?? 0
        var request: [String: Any] = ["patch": patch, "requestId": UUID().uuidString, "conversation": selected]
        if let id = surface?.touchID { request["touchID"] = id }
        await perform("surface", request)
    }
    #endif
    func markWorkspaceActionsSaved(_ actionIDs: [String]) async {
        let valid = actionIDs.filter { !$0.isEmpty }
        guard !valid.isEmpty, active, !(workspace?.allActions.isEmpty ?? true) else { return }
        _ = await perform("workspace", [
            "fields": ["kind": "markSaved", "revision": workspace?.revision ?? 0, "actionIds": valid],
            "requestId": UUID().uuidString,
        ])
    }

    func isWorkspaceActionSaved(_ action: AssistantAction) -> Bool {
        if action.saved == true { return true }
        let entry = workspaceDrafts.entry(for: action)
        switch action.kind {
        case .event:
            if entry.eventSubmitted { return true }
            if let opID = UUID(uuidString: action.id) {
                let writes = OccurrenceStore.shared.pendingWrites
                if writes.hasAssistantReceipt(opID) { return true }
                if let pending = writes.pending.first(where: { $0.input.assistantOperationID == opID }),
                   pending.state == .awaitingReadBack {
                    return true
                }
            }
            return false
        case .eventUpdate, .eventCancel, .eventRsvp, .mailDraft, .mailTriage,
                .whatsAppDraft, .whatsAppTriage, .taskUpdate, .noteUpdate,
                .alarm, .routineAction, .takenLog, .mealUpdate:
            return entry.phase == .saved
        case .task:
            return entry.taskSaved
        case .meal:
            #if BANANA_MODULE_FOOD
            if let id = UUID(uuidString: action.id),
               WellnessStore.shared.meals.contains(where: { $0.id == id }) {
                return true
            }
            #endif
            return false
        case .note:
            #if BANANA_MODULE_NOTES
            if let id = UUID(uuidString: action.id),
               VoiceNoteStore.shared.notes.contains(where: { $0.id == id }) {
                return true
            }
            #endif
            return false
        case .search, .navigation:
            return false
        }
    }

    private func liveSavedWorkspaceActionIDs() -> [String] {
        (workspace?.allActions ?? []).filter { isWorkspaceActionSaved($0) }.map(\.id)
    }

    func dismissWorkspace(actionID: String? = nil) async {
        if let actionID {
            let currentIDs = workspace?.allActions.map(\.id) ?? []
            guard currentIDs.contains(actionID) else { return }
            if await perform("workspace", ["fields": ["kind": "dismiss", "revision": workspace?.revision ?? 0, "actionId": actionID], "requestId": UUID().uuidString]) {
                workspaceDrafts.remove(actionID: actionID)
            }
            return
        }
        guard !(workspace?.allActions.isEmpty ?? true) else { return }
        if await perform("workspace", ["fields": ["kind": "dismiss", "revision": workspace?.revision ?? 0], "requestId": UUID().uuidString]) {
            workspaceDrafts.removeAll()
        }
    }
    #if DEBUG
    func injectDesignPreview(
        messages: [AssistantMessage],
        workspace: AssistantWorkspaceState? = nil,
        busy: Bool = false,
        streamingStatus: String? = nil,
        streamingText: String = "",
        conversations: [AssistantConversation] = [
            .init(id: "preview-1", title: "Physical therapy schedule"),
            .init(id: "preview-2", title: "Q1 planning notes"),
        ]
    ) {
        self.inDesignPreview = true
        self.transitions?.cancel()
        self.transitions = nil
        self.conversations = conversations
        self.selected = conversations.first?.id ?? "preview-1"
        self.messages = messages
        self.workspace = workspace
        self.busy = busy
        self.available = true
        self.checkingAvailability = false
        self.active = true
        self.error = nil
        if let streamingStatus, !streamingStatus.isEmpty {
            AssistantStreamingState.shared.updateStatus(streamingStatus, for: self.selected)
        } else if !streamingText.isEmpty {
            AssistantStreamingState.shared.update(text: streamingText, for: self.selected)
        } else {
            AssistantStreamingState.shared.clear()
        }
    }
    #endif

    private func resetRuntime() {
        historyGeneration &+= 1
        interruptedVoice = nil
        syncMirror.removeAll()
        pendingCloudImports.removeAll()
        pendingCloudRemovals.removeAll()
        cloudRemovedSyncIDs.removeAll()
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        failedPeerPrompt = nil
        lastSentPromptText = nil
        #endif
        transitions?.cancel()
        let previousHost = host
        host = nil
        if let previousHost { Task { await previousHost.stop() } }
        transitions = nil
        active = false
        busy = false
        sending = false
        changingConversation = false
        retryingInput = false
        selected = nil
        messages = []
        conversations = []
        savedNotes = [:]
        workspace = nil
        workspaceDrafts.removeAll()
        hasEarlier = false
        hasMoreConversations = false
        available = false
        checkingAvailability = true
        error = nil
        #if DEBUG
        summaryCount = 0
        #endif
        #if os(iOS)
        drainingOffline = false
        offline = AssistantOfflineLedger()
        #endif
        #if BANANA_MODULE_FOOD
        surface = nil
        #endif
        AssistantStreamingState.shared.clear()
    }

    func bindHistory(to owner: String) {
        guard !diagnostic, !AppSupport.isPiVerification, owner != historyOwner else { return }
        resetRuntime()
        historyOwner = owner
        historyFiles.bind(owner)
        loadSyncMirrorFromDisk()
        #if os(iOS)
        loadOfflineLedger()
        watchForMac()
        #endif
        savedNotes = (UserDefaults.standard.dictionary(forKey: savedNotesKey) as? [String: [[String: String]]] ?? [:])
            .mapValues { $0.compactMap { SavedNote($0) } }
        if started { setActive(true) }
    }

    func eraseHistory(for owner: String?) throws {
        let same = owner == historyOwner || diagnostic || AppSupport.isPiVerification
        if same { resetRuntime() }
        if diagnostic || AppSupport.isPiVerification {
            if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) { try FileManager.default.removeItem(at: directory) }
            UserDefaults.standard.removeObject(forKey: selectionKey)
            UserDefaults.standard.removeObject(forKey: savedNotesKey)
            AssistantHistoryFiles.eraseDrafts(legacyDraftKey, defaults: .standard)
        } else { try historyFiles.erase(owner) }
        if same && started { setActive(true) }
    }

    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    func setUseDesktopPeer(_ usePeer: Bool) async {
        if usePeer && desktopModel == nil {
            await reconnectDesktopLink()
            if desktopModel == nil {
                error = desktopUnavailableReason ?? DesktopPeerLink.Failure.unavailable.localizedDescription
                return
            }
        }
        await perform("setPeer", ["usePeer": usePeer])
    }

    func reconnectDesktopLink(presentError: Bool = false) async {
        setActive(true)
        await transitions?.value
        if desktopModel == nil {
            let reason = DesktopAssistantLink.shared.lastModelError
                ?? DesktopPeerLink.Failure.unavailable.localizedDescription
            desktopUnavailableReason = reason
            if presentError {
                error = reason
            }
        }
    }

    func retryFailedPromptOnDevice() async {
        guard let prompt = failedPeerPrompt else { return }
        failedPeerPrompt = nil
        error = nil
        await setUseDesktopPeer(false)
        _ = await send(prompt)
    }
    #endif

    #if os(iOS)
    var selectionUsesMac: Bool {
        #if DEBUG
        if simulatedMacReachable != nil { return true }
        #endif
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return AssistantRoute.selectionUsesMac(isPaired: isDesktopPaired, isDiagnostic: diagnostic, keptOnDevice: peerLockedLocal)
        #else
        return false
        #endif
    }

    var macReachable: Bool {
        #if DEBUG
        if let simulatedMacReachable { return simulatedMacReachable }
        #endif
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return desktopModel != nil
        #else
        return false
        #endif
    }

    var offlineRoute: AssistantRoute {
        AssistantRoute.resolve(selectionUsesMac: selectionUsesMac, macReachable: macReachable, remembered: rememberedOfflineChoice)
    }

    #if DEBUG
    nonisolated static func simulatedMacReachability(_ arguments: [String]) -> Bool? {
        guard let value = arguments.first(where: { $0.hasPrefix("--assistant-mac=") })?.dropFirst("--assistant-mac=".count) else { return nil }
        return value == "reachable" ? true : value == "unreachable" ? false : nil
    }
    #endif

    func chooseOffline(_ choice: AssistantOfflineChoice, text: String) async -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, selected != nil else { return false }
        if rememberedOfflineChoice != choice {
            rememberedOfflineChoice = choice
            choice.remember(in: .standard, key: offlineChoiceKey)
        }
        switch choice {
        case .answerOnDevice: return await answerOnDevice(words, id: UUID().uuidString)
        case .sendWhenMacIsBack: return waitForMac(words)
        }
    }

    func cancelWaiting(_ id: String) {
        guard offline.cancel(id) != nil else { return }
        saveOfflineLedger()
    }

    func answerWaitingOnDevice(_ id: String) async {
        guard let item = offline.waiting.first(where: { $0.id == id }), item.conversation == selected else { return }
        _ = await answerOnDevice(item.text, id: item.id)
    }

    func redoOnMac(_ answer: String) {
        guard offline.redoOnMac(answer, id: UUID().uuidString) != nil else { return }
        saveOfflineLedger()
        watchForMac()
        drainOfflineQueue()
    }

    private func answerOnDevice(_ text: String, id: String) async -> Bool {
        guard let conversation = selected else { return false }
        guard offlineRoute.offersChoice else {
            guard await send(text, requestID: id) else { return false }
            offline.handedToMac(id)
            saveOfflineLedger()
            return true
        }
        let generation = historyGeneration, last = messages.last?.id
        guard await send(text, requestID: id), generation == historyGeneration else { return false }
        offline.answeringOnDevice(id: id, conversation: conversation, text: text, after: last)
        if !busy { settleOfflineAnswers() }
        saveOfflineLedger()
        return true
    }

    private func waitForMac(_ text: String) -> Bool {
        guard let conversation = selected, offline.enqueue(id: UUID().uuidString, conversation: conversation, text: text) != nil else { return false }
        saveOfflineLedger()
        watchForMac()
        drainOfflineQueue()
        return true
    }

    private func settleOfflineAnswers() {
        guard let selected, !busy else { return }
        let before = offline
        offline.settle(conversation: selected,
                       entries: messages.map { AssistantOfflineLedger.Entry(id: $0.id, role: $0.role, text: $0.text) })
        if offline != before { saveOfflineLedger() }
    }

    private func drainOfflineQueue() {
        guard !drainingOffline, active, available, !busy, !sending, !changingConversation, !retryingInput,
              !FileManager.default.fileExists(atPath: pendingURL.path(percentEncoded: false)),
              let item = offline.next(macReachable: macReachable) else { return }
        drainingOffline = true
        let generation = historyGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let handed = await self.handToMac(item, generation: generation)
            guard self.historyGeneration == generation else { return }
            self.drainingOffline = false
            if handed { self.drainOfflineQueue() }
        }
    }

    private func handToMac(_ item: AssistantOfflineLedger.Waiting, generation: UInt64) async -> Bool {
        if item.conversation != selected {
            do {
                _ = try await call("select", ["id": item.conversation])
            } catch {
                guard historyGeneration == generation else { return false }
                if Self.message(error).contains("Conversation not found") {
                    offline.cancel(item.id)
                    saveOfflineLedger()
                    return true
                }
                return false
            }
        }
        guard historyGeneration == generation, selected == item.conversation, macReachable,
              offline.waiting.contains(item), await send(item.text, requestID: item.id),
              historyGeneration == generation else { return false }
        offline.handedToMac(item.id)
        saveOfflineLedger()
        return true
    }

    private func watchForMac() {
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard macWatch == nil, !diagnostic, !offline.waiting.isEmpty, isDesktopPaired,
              UIApplication.shared.applicationState == .active else { return }
        macWatch = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.offline.waiting.isEmpty, self.isDesktopPaired,
                  UIApplication.shared.applicationState == .active {
                let link = DesktopAssistantLink.shared
                await link.probeAvailabilityIfNeeded()
                if link.lastConnectedModel != nil { self.macAnswered() }
                try? await Task.sleep(for: .seconds(DesktopAssistantLink.probeFreshness))
            }
            self?.macWatch = nil
        }
        #endif
    }

    private func macAnswered() {
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard !offline.waiting.isEmpty else { return }
        if !started {
            activate()
        } else if desktopModel == nil {
            guard active else { return }
            refreshHostPending = true
            refreshHostIfIdle()
        } else {
            drainOfflineQueue()
        }
        #endif
    }

    private func loadOfflineLedger() {
        offline = AssistantOfflineLedger.decoded(try? Data(contentsOf: offlineURL))
    }

    private func saveOfflineLedger() {
        do {
            if offline.isEmpty {
                if FileManager.default.fileExists(atPath: offlineURL.path(percentEncoded: false)) { try FileManager.default.removeItem(at: offlineURL) }
                return
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try offline.encoded().write(to: offlineURL, options: .atomic)
        } catch {}
    }
    #endif

    func deleteConversation(_ id: String) async {
        let draftKey = AssistantHistoryFiles.draftKey(legacyDraftKey, conversation: id)
        let generation = historyGeneration
        AssistantStreamingState.shared.clear()
        await perform("deleteConversation", ["id": id])
        if generation == historyGeneration, error == nil {
            UserDefaults.standard.removeObject(forKey: draftKey)
            #if os(iOS)
            offline.forget(conversation: id)
            saveOfflineLedger()
            #endif
            if let pending = interruptedVoice, pending.conversation == id { discardInterruptedVoice(pending) }
        }
        if !diagnostic {
            await postTurnSync()
        }
    }

    func clearHistory() async {
        let generation = historyGeneration
        let previous = transitions
        let task = Task { [weak self] in
            await previous?.value
            guard let self, self.historyGeneration == generation else { return }
            do {
                AssistantStreamingState.shared.clear()
                var deletedIds = self.diagnostic ? Set<String>() : Set(self.syncMirror.keys)
                if !self.diagnostic, let liveHost = self.host, self.active, !(await liveHost.isStopped) {
                    if let exported = try? await self.exportFromHost(liveHost) {
                        for conversation in exported { deletedIds.insert(conversation.syncId) }
                    }
                }
                guard self.historyGeneration == generation else { return }
                self.active = false
                if let host = self.host { _ = try await host.request("deactivate"); await host.stop() }
                guard self.historyGeneration == generation else { return }
                self.host = nil
                if self.diagnostic || AppSupport.isPiVerification {
                    if FileManager.default.fileExists(atPath: self.directory.path(percentEncoded: false)) { try FileManager.default.removeItem(at: self.directory) }
                    UserDefaults.standard.removeObject(forKey: self.selectionKey)
                    UserDefaults.standard.removeObject(forKey: self.savedNotesKey)
                    AssistantHistoryFiles.eraseDrafts(self.legacyDraftKey, defaults: .standard)
                } else {
                    try self.historyFiles.erase(self.historyOwner)
                }
                self.savedNotes = [:]
                self.selected = nil; self.messages = []; self.conversations = []; self.workspace = nil; self.workspaceDrafts.removeAll(); self.busy = false
                #if os(iOS)
                self.offline = AssistantOfflineLedger()
                #endif
                #if BANANA_MODULE_FOOD
                self.surface = nil
                #endif
                if !self.diagnostic {
                    let nowMs = (Date().timeIntervalSince1970 * 1000).rounded()
                    var clearedMirror: [String: AssistantSyncedConversation] = [:]
                    for syncId in deletedIds {
                        let existingUpdated = self.syncMirror[syncId]?.updatedAt ?? 0
                        clearedMirror[syncId] = AssistantSyncedConversation(
                            syncId: syncId,
                            title: "Deleted conversation",
                            updatedAt: max(existingUpdated, nowMs),
                            deletedAt: nowMs,
                            messages: []
                        )
                    }
                    self.syncMirror = Self.boundedMirror(clearedMirror)
                    self.pendingCloudImports.removeAll()
                    self.pendingCloudRemovals.removeAll()
                    self.cloudRemovedSyncIDs.removeAll()
                    self.saveSyncMirrorToDisk()
                }
                let created = try await self.makeHost()
                guard self.historyGeneration == generation else {
                    await created.stop()
                    return
                }
                self.host = created; self.active = true
                _ = try await self.call("activate")
                guard self.historyGeneration == generation else { return }
                if !self.diagnostic && !deletedIds.isEmpty {
                    MoveOver.changed(type: AssistantConversationAdapter.type, ids: Array(deletedIds).sorted())
                    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if self.desktopModel != nil {
                        Task { [weak self] in await self?.syncWithDesktopPeer() }
                    }
                    #endif
                }
            } catch { self.error = Self.message(error) }
        }
        transitions = task
        await task.value
    }
    @discardableResult
    private func perform(_ operation: String, _ payload: [String: Any] = [:]) async -> Bool {
        let generation = historyGeneration
        do {
            error = nil
            _ = try await call(operation, payload)
            return historyGeneration == generation
        } catch {
            if historyGeneration == generation { self.error = Self.message(error) }
            return false
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    #if DEBUG
    private func writeVerificationState(resources: [String: Int]? = nil) {
        guard ProcessInfo.processInfo.arguments.contains("--assistant-lifecycle-verify") else { return }
        if resources == nil, let host {
            let generation = historyGeneration
            Task { @MainActor [weak self] in
                let snapshot = await host.resources
                guard let self, self.historyGeneration == generation else { return }
                self.writeVerificationState(resources: snapshot)
            }
            return
        }
        let state: [String: Any] = ["run": AssistantVerification.runIdentifier, "active": active, "busy": busy, "selected": selected ?? "",
                                  "backgrounds": verificationBackgrounds, "activations": verificationActivations,
                                  "resources": resources ?? [:], "fixtureNotes": fixtureNoteCount]
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "pi-app-lifecycle-state.json")
        try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    func verifyColdReopen() async throws {
        await transitions?.value
        let conversation = selected
        _ = try await call("deactivate")
        await host?.stop(); host = nil; active = false
        messages = []; conversations = []; selected = nil
        host = try await makeHost(); active = true
        _ = try await call("activate", ["selected": conversation ?? ""])
    }

    private func updateFixtureCount() {
        #if BANANA_MODULE_NOTES
        fixtureNoteCount = ((try? JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: fixtureDirectory.appending(path: "fixture-notes.json")))) ?? []).count
        #endif
    }
    #endif

    #if os(iOS)
    private func beginBackgroundCleanup() {
        guard host != nil, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save assistant work") { [weak self] in
            MainActor.assumeIsolated {
                let previousHost = self?.host
                self?.host = nil
                self?.active = false
                if let previousHost { Task { await previousHost.stop() } }
                self?.endBackgroundCleanup()
            }
        }
    }
    private func endBackgroundCleanup() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif

    private struct ExportSyncEnvelope: Decodable {
        var conversations: [AssistantSyncedConversation]
    }

    private struct PeerSyncPayload: Codable {
        var deviceId: String?
        var conversations: [AssistantSyncedConversation]
    }

    private var syncMirrorURL: URL {
        directory.appending(path: "pi-sync-mirror.json")
    }

    private var databaseURL: URL {
        directory.appending(path: "agent.sqlite")
    }

    private var syncStampURL: URL {
        directory.appending(path: "pi-sync-mirror-source.json")
    }

    private var syncDeviceID: String {
        let key = diagnostic ? "assistant.test.sync.deviceId" : "assistant.sync.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    private func loadSyncMirrorFromDisk() {
        guard !diagnostic,
              let data = try? Data(contentsOf: syncMirrorURL),
              let loaded = try? JSONDecoder().decode([String: AssistantSyncedConversation].self, from: data) else {
            syncMirror = [:]
            return
        }
        syncMirror = Self.boundedMirror(loaded)
    }

    private func saveSyncMirrorToDisk() {
        guard !diagnostic else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(syncMirror)
            try data.write(to: syncMirrorURL, options: .atomic)
        } catch {}
    }

    private static func hasSyncDelta(previous: AssistantSyncedConversation?, next: AssistantSyncedConversation) -> Bool {
        guard let previous else { return true }
        return previous.deletedAt != next.deletedAt
            || previous.messages != next.messages
            || Int64(previous.updatedAt.rounded()) != Int64(next.updatedAt.rounded())
    }

    private static func boundedMirror(_ entries: [String: AssistantSyncedConversation]) -> [String: AssistantSyncedConversation] {
        guard entries.count > 60 else { return entries }
        let live = entries.values.filter { $0.deletedAt == nil }.sorted { $0.updatedAt > $1.updatedAt }.prefix(40)
        let tombstones = entries.values.filter { $0.deletedAt != nil }.sorted { $0.updatedAt > $1.updatedAt }.prefix(20)
        var kept: [String: AssistantSyncedConversation] = [:]
        for item in live { kept[item.syncId] = item }
        for item in tombstones { kept[item.syncId] = item }
        return kept
    }

    private func performSerializedSyncWork<T>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let generation = historyGeneration
        let previous = syncTaskQueue
        var captured: Result<T, Error>?
        let step = Task { @MainActor in
            _ = await previous?.value
            _ = await self.transitions?.value
            do {
                guard self.historyGeneration == generation else { throw CancellationError() }
                captured = .success(try await work())
            } catch {
                captured = .failure(error)
            }
        }
        syncTaskQueue = Task { _ = await step.value }
        await step.value
        return try captured!.get()
    }

    private func hasLiveHost() async -> Bool {
        guard active, let host else { return false }
        return !(await host.isStopped)
    }

    private func withActiveOrTemporaryHost<T>(_ work: @MainActor (AppleRuntimeHost) async throws -> T) async throws -> T {
        try await AssistantTemporaryHostLease.run(
            liveHost: {
                guard self.active, let liveHost = self.host, !(await liveHost.isStopped) else { return nil }
                return liveHost
            },
            makeHost: {
                let started = ContinuousClock.now
                let temp = try await self.makeSyncHost()
                let elapsed = started.duration(to: .now)
                PlaybackDiagnostics.shared.log("🤖 assistant", "sync host started in \(Int(elapsed / .milliseconds(1))) ms")
                return temp
            },
            activate: { temp in
                _ = try await temp.request("activate", payload: "{\"selected\":\"\"}")
            },
            deactivate: { temp in
                _ = try? await temp.request("deactivate")
            },
            stop: { temp in
                await temp.stop()
            },
            work: { try await work($0) }
        )
    }

    private func exportFromHost(_ runtimeHost: AppleRuntimeHost) async throws -> [AssistantSyncedConversation] {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: ["deviceId": syncDeviceID]), as: UTF8.self)
        let raw = try await runtimeHost.request("exportSync", payload: json)
        return try JSONDecoder().decode(ExportSyncEnvelope.self, from: Data(raw.utf8)).conversations
    }

    private func importIntoHost(_ conversations: [AssistantSyncedConversation], runtimeHost: AppleRuntimeHost) async throws {
        guard !conversations.isEmpty else { return }
        let payload = PeerSyncPayload(deviceId: syncDeviceID, conversations: conversations)
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        _ = try await runtimeHost.request("importSync", payload: json)
    }

    private func pendingImportItems() -> [AssistantSyncedConversation] {
        var combined = pendingCloudImports
        let nowMs = (Date().timeIntervalSince1970 * 1000).rounded()
        for removedId in pendingCloudRemovals {
            combined.append(AssistantSyncedConversation(
                syncId: removedId,
                title: "Deleted conversation",
                updatedAt: nowMs,
                deletedAt: nowMs,
                messages: []
            ))
        }
        return combined
    }

    private func applyPendingCloudSync(to runtimeHost: AppleRuntimeHost) async {
        guard !diagnostic else { return }
        let generation = historyGeneration
        let pending = pendingImportItems()
        guard !pending.isEmpty else { return }
        pendingCloudImports.removeAll()
        pendingCloudRemovals.removeAll()
        do {
            try await importIntoHost(pending, runtimeHost: runtimeHost)
        } catch {
            guard historyGeneration == generation else { return }
            for item in pending {
                if item.deletedAt != nil && !syncMirror.keys.contains(item.syncId) {
                    pendingCloudRemovals.insert(item.syncId)
                } else {
                    pendingCloudImports.append(item)
                }
            }
        }
    }

    private func updateSyncMirror(with exported: [AssistantSyncedConversation], notifyChanges: Bool) {
        var next = syncMirror
        var changed: [String] = []
        for item in exported {
            if cloudRemovedSyncIDs.contains(item.syncId) { continue }
            let merged = AssistantSyncedConversation.merged(local: next[item.syncId], incoming: item).merged
            if Self.hasSyncDelta(previous: next[item.syncId], next: merged) {
                changed.append(item.syncId)
            }
            next[item.syncId] = merged
        }
        next = Self.boundedMirror(next)
        if next != syncMirror {
            syncMirror = next
            saveSyncMirrorToDisk()
        }
        if notifyChanges && !changed.isEmpty {
            MoveOver.changed(type: AssistantConversationAdapter.type, ids: Array(Set(changed)).sorted())
        }
    }

    private func mergedOutboundConversations(exported: [AssistantSyncedConversation]) -> [AssistantSyncedConversation] {
        var byID: [String: AssistantSyncedConversation] = Dictionary(
            exported.map { ($0.syncId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for (syncId, cached) in syncMirror where cached.deletedAt != nil && byID[syncId] == nil {
            byID[syncId] = cached
        }
        return Array(byID.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(40))
    }

    func refreshSyncCache() async {
        let generation = historyGeneration
        guard !diagnostic else { return }
        let database = databaseURL, stampURL = syncStampURL
        let exported = FileManager.default.fileExists(atPath: syncMirrorURL.path(percentEncoded: false)) ? AssistantDatabaseStamp.load(from: stampURL) : nil
        let decision = AssistantSyncRefresh.decide(
            liveHost: await hasLiveHost(),
            pendingCloudChanges: !pendingCloudImports.isEmpty || !pendingCloudRemovals.isEmpty,
            database: AssistantDatabaseStamp.read(database: database),
            exported: exported
        )
        guard decision == .export else { return }
        _ = try? await performSerializedSyncWork {
            let temporary = !(await self.hasLiveHost())
            try await self.withActiveOrTemporaryHost { runtimeHost in
                await self.applyPendingCloudSync(to: runtimeHost)
                let exported = try await self.exportFromHost(runtimeHost)
                guard self.historyGeneration == generation else { throw CancellationError() }
                self.updateSyncMirror(with: exported, notifyChanges: true)
            }
            guard temporary, !(await self.hasLiveHost()), self.historyGeneration == generation else { return }
            try? AssistantDatabaseStamp.read(database: database)?.save(to: stampURL)
        }
    }

    private func postActivateSync() async {
        await refreshSyncCache()
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if desktopModel != nil {
            await syncWithDesktopPeer()
        }
        #endif
    }

    private func postTurnSync() async {
        await refreshSyncCache()
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if desktopModel != nil {
            await syncWithDesktopPeer()
        }
        #endif
    }

    func exchangePeerSync(_ raw: String) async throws -> String {
        let generation = historyGeneration
        let incoming = (try? JSONDecoder().decode(PeerSyncPayload.self, from: Data(raw.utf8)))?.conversations ?? []
        return try await performSerializedSyncWork {
            try await self.withActiveOrTemporaryHost { runtimeHost in
                await self.applyPendingCloudSync(to: runtimeHost)
                guard self.historyGeneration == generation else { throw CancellationError() }
                if !incoming.isEmpty {
                    try await self.importIntoHost(incoming, runtimeHost: runtimeHost)
                }
                let exported = try await self.exportFromHost(runtimeHost)
                guard self.historyGeneration == generation else { throw CancellationError() }
                self.updateSyncMirror(with: exported, notifyChanges: true)
                let outbound = self.mergedOutboundConversations(exported: exported)
                let reply = ExportSyncEnvelopeResponse(conversations: outbound)
                return String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
            }
        }
    }

    private struct ExportSyncEnvelopeResponse: Encodable {
        var conversations: [AssistantSyncedConversation]
    }

    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    func syncWithDesktopPeer() async {
        let generation = historyGeneration
        guard !diagnostic, DesktopAssistantLink.shared.isPaired, !peerSyncInFlight else { return }
        peerSyncInFlight = true
        defer { peerSyncInFlight = false }
        _ = try? await performSerializedSyncWork {
            try await AssistantPeerSyncPass.run(
                withHost: { work in
                    try await self.withActiveOrTemporaryHost { runtimeHost in
                        try await work(runtimeHost)
                    }
                },
                export: { runtimeHost in
                    await self.applyPendingCloudSync(to: runtimeHost)
                    let exported = try await self.exportFromHost(runtimeHost)
                    guard self.historyGeneration == generation else { throw CancellationError() }
                    self.updateSyncMirror(with: exported, notifyChanges: true)
                    return self.mergedOutboundConversations(exported: exported)
                },
                exchange: { outbound in
                    guard self.historyGeneration == generation else { throw CancellationError() }
                    let payload = PeerSyncPayload(deviceId: self.syncDeviceID, conversations: outbound)
                    let requestJSON = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
                    let replyJSON = try await DesktopAssistantLink.shared.syncConversations(requestJSON)
                    guard self.historyGeneration == generation else { throw CancellationError() }
                    return try JSONDecoder().decode(ExportSyncEnvelope.self, from: Data(replyJSON.utf8)).conversations
                },
                importPeer: { runtimeHost, peerConversations in
                    try await self.importIntoHost(peerConversations, runtimeHost: runtimeHost)
                    let updatedExport = try await self.exportFromHost(runtimeHost)
                    guard self.historyGeneration == generation else { throw CancellationError() }
                    self.updateSyncMirror(with: updatedExport, notifyChanges: true)
                }
            )
        }
    }
    #endif
}

extension AssistantStore: AssistantConversationSyncSource {
    func syncSnapshotConversations() -> [String: AssistantSyncedConversation] {
        guard !diagnostic else { return [:] }
        return syncMirror
    }

    func syncSeedClock(for syncId: String) -> Date? {
        guard !diagnostic, let conversation = syncMirror[syncId], conversation.updatedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: conversation.updatedAt / 1000.0)
    }

    func adoptSyncedConversationsFromCloud(_ incoming: [AssistantSyncedConversation]) -> [String: SyncApplied] {
        guard !diagnostic, !incoming.isEmpty else { return [:] }
        var outcomes: [String: SyncApplied] = [:]
        var toImport: [AssistantSyncedConversation] = []
        for item in incoming {
            cloudRemovedSyncIDs.remove(item.syncId)
            pendingCloudRemovals.remove(item.syncId)
            let (merged, localHadNewerOrExtra) = AssistantSyncedConversation.merged(local: syncMirror[item.syncId], incoming: item)
            syncMirror[item.syncId] = merged
            toImport.append(merged)
            outcomes[item.syncId] = localHadNewerOrExtra ? .keptOwn : .taken
        }
        syncMirror = Self.boundedMirror(syncMirror)
        saveSyncMirrorToDisk()
        pendingCloudImports.append(contentsOf: toImport)
        Task { [weak self] in
            await self?.refreshSyncCache()
        }
        return outcomes
    }

    func removeSyncedConversationsFromCloud(_ ids: [String]) {
        guard !diagnostic, !ids.isEmpty else { return }
        for id in ids {
            syncMirror.removeValue(forKey: id)
            cloudRemovedSyncIDs.insert(id)
            pendingCloudRemovals.insert(id)
        }
        saveSyncMirrorToDisk()
        Task { [weak self] in
            await self?.refreshSyncCache()
        }
    }
}

#endif

#if DEBUG
extension AssistantStore {
    static var isStoreCapture: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--store-capture") && arguments.contains("--assistant-canned")
    }

    func injectStoreCaptureConversation() {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        func at(_ hour: Int, _ minute: Int) -> String {
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow) ?? tomorrow
            return date.formatted(.iso8601)
        }
        func item(_ title: String, _ start: (Int, Int), _ end: (Int, Int)) -> AssistantAgenda.Item {
            .init(title: title, start: at(start.0, start.1), end: at(end.0, end.1), kind: "event", hasScheduledTime: true)
        }
        let agenda = AssistantAgenda(
            date: AssistantLocalDay.key(tomorrow, calendar: AssistantLocalDay.calendar(.current)),
            timeZone: TimeZone.current.identifier,
            items: [item("Design sync", (9, 30), (10, 15)), item("Dentist", (13, 0), (14, 0)), item("Board prep", (15, 30), (16, 30))],
            hasMore: false, sampleData: nil)
        conversations = [AssistantConversation(id: "store-capture", title: "Tomorrow")]
        selected = "store-capture"
        messages = [
            AssistantMessage(id: "q1", role: "user", text: "What's on tomorrow?"),
            AssistantMessage(id: "a1", role: "assistant", text: "Three things tomorrow, and a long gap in the morning.", agenda: agenda),
            AssistantMessage(id: "q2", role: "user", text: "When am I free?"),
            AssistantMessage(id: "a2", role: "assistant",
                            text: "Tomorrow you're free from 10:15 AM to 1:00 PM and from 2:00 to 3:30 PM. After 4:30 PM nothing else is planned."),
        ]
        available = true
        checkingAvailability = false
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        let previewMode = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("--desktop-link-preview=") })
            .map { String($0.dropFirst("--desktop-link-preview=".count)) }
        if previewMode == "unavailable" {
            desktopModel = nil
            desktopModelName = nil
            desktopRouteLabel = nil
            desktopUnavailableReason = "Could not reach Noor’s Mac."
            selectionUsesPeer = false
        } else {
            let previewModel = DesktopAssistantLink.Model(
                modelId: "gemma-4",
                name: "Gemma 4",
                contextWindow: 131_072,
                maxTokens: 4096,
                thinkingLevel: "low"
            )
            desktopModel = previewModel
            desktopModelName = previewModel.name
            desktopRouteLabel = DesktopPeerLink.Route.local.rawValue
            desktopUnavailableReason = nil
            selectionUsesPeer = (previewMode != "local")
        }
        #endif
        availabilityReason = modelLocation
    }
}
#endif
