#if BANANA_AI
import Combine
import Foundation
import JavaScriptCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct AssistantMessage: Decodable, Identifiable, Equatable {
    var id: String
    var role: String
    var text: String
    var agenda: AssistantAgenda? = nil
    var card: AssistantCard? = nil
}

/// Schedule presentation uses native dates, never model-generated clock conversions.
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
    var error: String?
    #if BANANA_MODULE_FOOD
    var surface: AssistantNutritionSurface?
    #endif
    var workspace: AssistantWorkspaceState?
}

/// Live token preview isolated from `AssistantStore` so per-token updates only invalidate the leaf preview row.
@MainActor
final class AssistantStreamingState: ObservableObject {
    static let shared = AssistantStreamingState()
    @Published private(set) var text = ""
    @Published private(set) var conversationID: String?

    func update(text: String, for conversationID: String?) {
        if self.text == text && self.conversationID == conversationID { return }
        self.text = text
        self.conversationID = conversationID
    }

    func clear() {
        if text.isEmpty && conversationID == nil { return }
        text = ""
        conversationID = nil
    }
}

/// SwiftUI state is a view of Pi's durable records. Pi owns conversations and execution.
@MainActor
final class AssistantStore: ObservableObject {
    static let shared = AssistantStore()
    @Published private(set) var conversations: [AssistantConversation] = []
    @Published private(set) var messages: [AssistantMessage] = []
    @Published private(set) var selected: String?
    @Published private(set) var busy = false
    @Published private(set) var sending = false
    @Published private(set) var available = false
    @Published private(set) var loadingLocalModel = false
    @Published private(set) var availabilityReason = "Checking Apple Intelligence…"
    @Published private(set) var hasEarlier = false
    @Published private(set) var hasMoreConversations = false
    @Published private(set) var workspace: AssistantWorkspaceState?
    #if BANANA_MODULE_FOOD
    @Published private(set) var surface: AssistantNutritionSurface?
    #endif
    @Published private(set) var updatingSurface = false
    /// A nutrition surface is on screen. Only a build with Food has one.
    var hasSurface: Bool {
        #if BANANA_MODULE_FOOD
        surface != nil
        #else
        false
        #endif
    }
    @Published var error: String?
    /// Notes Pi saved, by conversation, in order: the conversation shows each as the note it
    /// is (its words, a way to it), not only as a "Saved a note" step.
    @Published private(set) var savedNotes: [String: [SavedNote]] = [:]
    var isDiagnostic: Bool { diagnostic }
    #if DEBUG
    @Published private(set) var fixtureNoteCount = 0
    private(set) var verificationBackgrounds = 0
    private(set) var verificationActivations = 0
    private(set) var verificationResumedBackgrounds = 0
    private(set) var verificationClosedResources: [String: Int] = [:]
    #endif
    private var host: AppleRuntimeHost?
    private var active = false
    private var started = false
    private var retryingInput = false
    private var transitions: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var diagnostic = false
    /// Whether the running Pi was started on the Mac's own model (vs Apple's, while it isn't ready).
    private var hostUsesLocalModel = false
    private var hostLocalModelId: String? = nil
    #if os(macOS)
    private var refreshHostPending = false
    #endif
    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    private var desktopModel: DesktopAssistantLink.Model?
    private var desktopRecipient: String?
    private var selectionUsesPeer = false
    #endif
    var modelLocation: String {
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if selectionUsesPeer { return "On your Mac" }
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
    #endif
    private struct PendingInput: Codable { var conversation: String; var text: String; var requestId: String }
    private var directory: URL {
        AppSupport.directory.appendingPathComponent(diagnostic ? "PiDiagnostics" : "PiAssistant", isDirectory: true)
    }
    private var pendingURL: URL { directory.appendingPathComponent("pending-input.json") }
    private var fixtureDirectory: URL { AppSupport.directory.appendingPathComponent("PiDiagnosticNotes", isDirectory: true) }
    private var selectionKey: String {
        if AppSupport.isPiVerification { return "assistant.verification.selection" }
        return diagnostic ? "assistant.test.selection" : "assistant.selection"
    }

    private init() {
        #if DEBUG
        diagnostic = (ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-test-navigation"))
        if diagnostic && ProcessInfo.processInfo.arguments.contains("--assistant-reset") {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: fixtureDirectory)
            UserDefaults.standard.removeObject(forKey: selectionKey)
            UserDefaults.standard.removeObject(forKey: "assistant.test.draft")
            UserDefaults.standard.removeObject(forKey: Self.savedNotesKey(diagnostic: true))
        }
        #endif
        #if DEBUG
        if Self.isStoreCapture { injectStoreCaptureConversation() }
        #endif
        savedNotes = (UserDefaults.standard.dictionary(forKey: savedNotesKey) as? [String: [[String: String]]] ?? [:])
            .mapValues { $0.compactMap { SavedNote($0) } }
        #if os(iOS)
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
            }
        })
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
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.host?.stop()
                MacLocalInference.shared.stop()
            }
        })
        #endif
    }

    private func makeHost() throws -> AppleRuntimeHost {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let host = try AppleRuntimeHost(databasePath: directory.appendingPathComponent("agent.sqlite").path) { [weak self] message, passed in
            if !passed { self?.error = message }
        }
        host.toolHandler = { [weak self] request in
            guard let self else { throw AssistantFailure(message: "The assistant is unavailable.") }
            #if !BANANA_PUBLIC
            if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any],
               let name = value["name"] as? String, ["read_mail_thread", "read_mail_inbox", "read_mail_attachments"].contains(name),
               let args = value["arguments"] as? [String: Any] {
                #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                guard self.desktopModel == nil || value["deviceEvidenceOnly"] as? Bool == true else {
                    throw AssistantFailure(message: "Select the on-device model to read an email thread.")
                }
                #endif
                switch name {
                case "read_mail_inbox":
                    return try await AssistantWorkspace.readMailInbox(args)
                case "read_mail_attachments":
                    return try await AssistantWorkspace.readMailAttachments(args)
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
                    guard self.desktopModel == nil || value["deviceEvidenceOnly"] as? Bool == true else {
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
            if self.diagnostic {
                let result = try AssistantFixtureTools.execute(request, directory: self.fixtureDirectory)
                self.updateFixtureCount()
                self.recordSavedNote(request)
                return result
            }
            #endif
            if let value = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any], value["name"] as? String == "day_plan" {
                await OccurrenceStore.shared.recomputeIfStale(reason: "assistant day plan")
            }
            let result = try await AssistantCapabilities.execute(request)
            self.recordSavedNote(request)
            return result
        }
        // The calls and what they returned, for a 👎 on an answer (Report a problem).
        if let tools = host.toolHandler {
            host.toolHandler = { [weak self] request in
                AssistantStreamingState.shared.clear()
                do {
                    let result = try await tools(request)
                    self?.noteToolCall(request, result: result)
                    return result
                } catch {
                    self?.noteToolCall(request, result: "failed: \(Self.message(error))")
                    throw error
                }
            }
        }
        host.eventHandler = { [weak self] event in self?.receive(event) }
        let workoutsAvailable: Bool = {
            #if BANANA_MODULE_WORKOUTS
            return ModuleStore.shared.includes(.workouts)
            #else
            return false
            #endif
        }()
        let podcastsAvailable: Bool = {
            #if BANANA_MODULE_PODCASTS
            return ModuleStore.shared.includes(.podcasts)
            #else
            return false
            #endif
        }()
        var configuration: [String: Any] = [
            "testModel": diagnostic,
            "mailAvailable": ModuleStore.shared.includes(.email),
            "workoutsAvailable": workoutsAvailable,
            "podcastsAvailable": podcastsAvailable,
        ]
        let emitDelta: @MainActor (String) -> Void = { [weak self] text in
            AssistantStreamingState.shared.update(text: text, for: self?.selected)
        }
        #if os(macOS)
        // The Mac's own model, once `LocalModel` has verified files on disk; Apple's on-device
        // model until then. Downloads start only when the user asks, never silently at launch.
        hostUsesLocalModel = false
        hostLocalModelId = nil
        if !diagnostic {
            LocalModel.shared.refreshStatus()
            if let local = MacLocalInference.shared.resolvedConfiguration(), MacLocalInference.shared.memoryAllows(local) {
                configuration["localModel"] = local.agent
                hostUsesLocalModel = true
                hostLocalModelId = local.modelId
                if AppSupport.isPiVerification { configuration["compactionKeepRecentTokens"] = 0 }
                host.modelHandler = { raw in
                    defer { AssistantStreamingState.shared.clear() }
                    return try await MacLocalInference.shared.generate(raw, onTextDelta: emitDelta)
                }
                host.modelStatusHandler = { MacLocalInference.shared.status }
            } else {
                host.modelHandler = { raw in
                    defer { AssistantStreamingState.shared.clear() }
                    return try await AppleFoundationModel.generate(raw, onTextDelta: emitDelta)
                }
            }
        }
        #endif
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        configuration["pairingSupported"] = true
        if let desktopModel, let desktopRecipient {
            configuration["localModel"] = desktopModel.agent
            configuration["pairedRecipient"] = desktopRecipient
            configuration["deviceModelStatus"] = AppleFoundationModel.availability()
            host.modelHandler = { raw in
                defer { AssistantStreamingState.shared.clear() }
                if let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                   input["backend"] as? String == "mac-local" {
                    do { return try await DesktopAssistantLink.shared.generate(raw) }
                    catch is CancellationError { throw CancellationError() }
                    catch { throw AssistantFailure(message: error.localizedDescription) }
                }
                return try await AppleFoundationModel.generate(raw, onTextDelta: emitDelta)
            }
            host.modelStatusHandler = { desktopModel.status }
        } else if !diagnostic {
            host.modelHandler = { raw in
                defer { AssistantStreamingState.shared.clear() }
                return try await AppleFoundationModel.generate(raw, onTextDelta: emitDelta)
            }
        }
        #endif
        let config = String(decoding: try JSONSerialization.data(withJSONObject: configuration), as: UTF8.self)
        host.context.setObject(config, forKeyedSubscript: "nativeAgentConfiguration" as NSString)
        guard let bootstrap = Bundle.main.url(forResource: "pi-bootstrap", withExtension: "js"),
              let agent = Bundle.main.url(forResource: "pi-agent", withExtension: "js") else {
            throw AssistantFailure(message: "The assistant resources are missing from this build.")
        }
        try host.load(bootstrap: bootstrap, script: agent)
        return host
    }

    private func refreshHostIfIdle() {
        #if os(macOS)
        guard refreshHostPending, active, !busy, !sending, !retryingInput, host?.hasPendingRequests != true,
              !FileManager.default.fileExists(atPath: pendingURL.path) else { return }
        refreshHostPending = false
        setActive(true)
        #endif
    }

    func activate() { started = true; setActive(true) }

    private func setActive(_ value: Bool) {
        #if DEBUG
        if Self.isStoreCapture { return }   // the canned conversation is all there is; no model starts
        #endif
        let previous = transitions
        transitions = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                if value {
                    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if !self.diagnostic && !self.busy && !self.sending {
                        let model = DesktopAssistantLink.hasSavedPairing ? await DesktopAssistantLink.shared.model() : nil
                        let recipient = model == nil ? nil : DesktopAssistantLink.shared.recipient
                        if !self.busy && !self.sending && (model != self.desktopModel || recipient != self.desktopRecipient) {
                            self.host?.stop()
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
                        }
                        let targetModelId = local ? resolved?.modelId : nil
                        // Rebuild an idle host when eligibility or selected model changes, preserving an active turn.
                        if let host = self.host, local != self.hostUsesLocalModel || targetModelId != self.hostLocalModelId {
                            if self.busy || self.sending || self.retryingInput || host.hasPendingRequests {
                                self.refreshHostPending = true
                            } else {
                                self.refreshHostPending = false
                                host.stop(); self.host = nil
                            }
                        }
                    }
                    #endif
                    if self.host?.isStopped == true { self.host?.stop(); self.host = nil }
                    if self.host == nil { self.host = try self.makeHost() }
                    self.active = true
                    _ = try await self.call("activate", ["selected": self.selected ?? UserDefaults.standard.string(forKey: self.selectionKey) ?? ""])
                    try await self.retryPendingInput()
                    #if DEBUG
                    self.verificationActivations += 1
                    self.verificationResumedBackgrounds = self.verificationBackgrounds
                    self.writeVerificationState()
                    #endif
                } else {
                    self.active = false
                    if let host = self.host { _ = try await host.request("deactivate") }
                    #if DEBUG
                    self.verificationBackgrounds += 1
                    self.verificationClosedResources = self.host?.resources ?? [:]
                    self.writeVerificationState()
                    #endif
                    #if os(iOS)
                    self.endBackgroundCleanup()
                    #endif
                }
            } catch {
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
            if !state.busy { AssistantStreamingState.shared.clear() }
            conversations = state.conversations; messages = state.messages; selected = state.selected
            #if BANANA_MODULE_FOOD
            surface = state.surface
            #endif
            workspace = state.workspace
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            selectionUsesPeer = state.usesPeer == true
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
            writeVerificationState()
            #endif
            refreshHostIfIdle()
            if active, !busy, !retryingInput, FileManager.default.fileExists(atPath: pendingURL.path) {
                Task { [weak self] in try? await self?.retryPendingInput() }
            }
        } else if let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let message = state["error"] as? String {
            error = message
        }
    }

    private func call(_ operation: String, _ payload: [String: Any] = [:]) async throws -> String {
        guard let host else { throw AssistantFailure(message: "The assistant is not ready yet.") }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        defer { refreshHostIfIdle() }
        return try await host.request(operation, payload: json)
    }

    func send(_ text: String) async -> Bool {
        guard active, available, !sending, !busy, let selected else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        sending = true; error = nil
        defer { sending = false; refreshHostIfIdle() }
        do {
            if FileManager.default.fileExists(atPath: pendingURL.path) {
                try await retryPendingInput()
                return false
            }
            let input = PendingInput(conversation: selected, text: trimmed, requestId: UUID().uuidString)
            try JSONEncoder().encode(input).write(to: pendingURL, options: .atomic)
            try await retryPendingInput()
            return true
        } catch { self.error = Self.message(error); return false }
    }

    private func retryPendingInput() async throws {
        guard active, !retryingInput, FileManager.default.fileExists(atPath: pendingURL.path) else { return }
        retryingInput = true
        defer { retryingInput = false; refreshHostIfIdle() }
        let input = try JSONDecoder().decode(PendingInput.self, from: Data(contentsOf: pendingURL))
        _ = try await call("select", ["id": input.conversation])
        _ = try await call("send", ["text": input.text, "requestId": input.requestId])
        try FileManager.default.removeItem(at: pendingURL)
    }

    /// The newest tool calls, per conversation, with what they returned: what a report on an
    /// answer carries. Only in memory, never written anywhere; each cut to 16 KB.
    struct ToolCall: Encodable, Equatable {
        var request: String
        var result: String
        var at: Date
    }
    private(set) var toolCalls: [String: [ToolCall]] = [:]
    /// The model answering, when it isn't Apple's (the Mac's own).
    private(set) var modelName: String?

    private func noteToolCall(_ request: String, result: String) {
        guard let conversation = selected else { return }
        if let envelope = try? JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any] {
            if let name = envelope["name"] as? String, ["read_mail_thread", "read_mail_inbox", "read_mail_attachments", "check_calendar_interval", "search_contacts"].contains(name) {
                return
            }
            if let fields = envelope["arguments"] as? [String: Any] {
                if fields["sourceStart"] != nil || fields["sourceEnd"] != nil || fields["sourceTool"] as? String == "read_mail_thread" { return }
                let kind = fields["kind"] as? String
                if kind == "search", fields["section"] as? String == "mail" { return }
                if kind == "mailDraft" || kind == "mailTriage" { return }
                if kind == "note", let source = fields["sourceRequest"] as? String,
                   source.range(of: #"\b(e-?mail|thread)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return }
            }
        }
        let cut = { (text: String) in text.count <= 16_384 ? text : String(text.prefix(16_384)) + "…" }
        var calls = toolCalls[conversation, default: []]
        calls.append(ToolCall(request: cut(request), result: cut(result), at: Date()))
        toolCalls[conversation] = Array(calls.suffix(20))
    }

    /// The conversation in front, its model, and the tool calls made in it.
    var reportFacts: (conversation: String?, model: String?, tools: [ToolCall]) {
        (selected, modelName, selected.flatMap { toolCalls[$0] } ?? [])
    }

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
        return Self.savedNotesKey(diagnostic: false)
    }

    /// After a successful create_note: remember which note this conversation made.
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

    /// The note behind the `index`-th "Saving a note" step of the loaded messages, counted from
    /// the newest, so earlier pages not loaded yet don't shift the match.
    func savedNote(forNoteStepFromNewest index: Int) -> SavedNote? {
        guard let selected, let list = savedNotes[selected], index < list.count else { return nil }
        return list[list.count - 1 - index]
    }

    func newConversation() async { AssistantStreamingState.shared.clear(); await perform("new") }
    func select(_ id: String) async { AssistantStreamingState.shared.clear(); await perform("select", ["id": id]) }
    func stop() async { AssistantStreamingState.shared.clear(); await perform("stop") }
    func loadEarlier() async { await perform("earlier") }
    func loadMoreConversations() async { await perform("moreConversations") }
    func compact() async { await perform("compact") }
    #if BANANA_MODULE_FOOD
    func updateSurface(_ patch: [String: Any]) async {
        guard active, !updatingSurface else { return }
        updatingSurface = true
        defer { updatingSurface = false }
        var patch = patch
        patch["revision"] = surface?.revision ?? 0
        await perform("surface", ["patch": patch, "requestId": UUID().uuidString])
    }
    #endif
    func dismissWorkspace(actionID: String? = nil) async {
        if let actionID {
            let currentIDs = workspace?.allActions.map(\.id) ?? []
            guard currentIDs.contains(actionID) else { return }
            await perform("workspace", ["fields": ["kind": "dismiss", "revision": workspace?.revision ?? 0, "actionId": actionID], "requestId": UUID().uuidString])
            return
        }
        guard !(workspace?.allActions.isEmpty ?? true) else { return }
        await perform("workspace", ["fields": ["kind": "dismiss", "revision": workspace?.revision ?? 0], "requestId": UUID().uuidString])
    }
    func clearHistory() async {
        let previous = transitions
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                self.active = false
                if let host = self.host { _ = try await host.request("deactivate"); host.stop() }
                self.host = nil
                if FileManager.default.fileExists(atPath: self.directory.path) { try FileManager.default.removeItem(at: self.directory) }
                UserDefaults.standard.removeObject(forKey: self.selectionKey)
                self.selected = nil; self.messages = []; self.conversations = []; self.workspace = nil; self.busy = false
                #if BANANA_MODULE_FOOD
                self.surface = nil
                #endif
                self.host = try self.makeHost(); self.active = true
                _ = try await self.call("activate")
            } catch { self.error = Self.message(error) }
        }
        transitions = task
        await task.value
    }
    private func perform(_ operation: String, _ payload: [String: Any] = [:]) async {
        do { error = nil; _ = try await call(operation, payload) }
        catch { self.error = Self.message(error) }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    #if DEBUG
    private func writeVerificationState() {
        guard ProcessInfo.processInfo.arguments.contains("--assistant-lifecycle-verify") else { return }
        let state: [String: Any] = ["run": AssistantVerification.runIdentifier, "active": active, "busy": busy, "selected": selected ?? "",
                                  "backgrounds": verificationBackgrounds, "activations": verificationActivations,
                                  "resources": host?.resources ?? [:], "fixtureNotes": fixtureNoteCount]
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pi-app-lifecycle-state.json")
        try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    func verifyColdReopen() async throws {
        await transitions?.value
        let conversation = selected
        _ = try await call("deactivate")
        host?.stop(); host = nil; active = false
        messages = []; conversations = []; selected = nil
        host = try makeHost(); active = true
        _ = try await call("activate", ["selected": conversation ?? ""])
    }

    private func updateFixtureCount() {
        #if BANANA_MODULE_NOTES
        fixtureNoteCount = ((try? JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: fixtureDirectory.appendingPathComponent("fixture-notes.json")))) ?? []).count
        #endif
    }
    #endif

    #if os(iOS)
    private func beginBackgroundCleanup() {
        guard host != nil, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save assistant work") { [weak self] in
            MainActor.assumeIsolated {
                self?.host?.stop(); self?.host = nil; self?.active = false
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
}

#endif

#if DEBUG
extension AssistantStore {
    /// `--store-capture --assistant-canned`: a marketing capture of the Assistant. A simulator cannot
    /// run a model, so the conversation is written out here, about the day the capture's calendar
    /// shows (`SmartScheduleStore.injectStoreCaptureAgenda`: design sync 9:30, dentist 1:00, board
    /// prep 3:30 tomorrow). Nothing is sent anywhere and no model is started.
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
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        // An iPhone or iPad linked to a Mac runs the Assistant on the Mac's model; the capture says so.
        selectionUsesPeer = true
        #endif
        availabilityReason = modelLocation
    }
}
#endif
