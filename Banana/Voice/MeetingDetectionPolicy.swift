#if BANANA_FEATURE_VOICE
import Foundation

struct RunningAppInfo: Equatable, Sendable {
    let bundleID: String
    let appName: String
    let isActive: Bool
}

struct AttributedAudioProcess: Equatable, Sendable {
    let pid: Int32
    let bundleID: String
    let appName: String
    let isRunningInput: Bool
    let isRunningOutput: Bool
}

struct CalendarMeetingCandidate: Equatable, Sendable {
    let eventID: String
    let title: String
    let start: Date
    let end: Date
    let hasJoinURL: Bool
    let attendees: [String]
}

struct MeetingSignals: Equatable, Sendable {
    let attributedInputProcesses: [AttributedAudioProcess]
    let runningApps: [RunningAppInfo]
    let activeBrowserURL: URL?
    let calendarEvent: CalendarMeetingCandidate?
    let selfBundleID: String

    init(
        attributedInputProcesses: [AttributedAudioProcess] = [],
        runningApps: [RunningAppInfo] = [],
        activeBrowserURL: URL? = nil,
        calendarEvent: CalendarMeetingCandidate? = nil,
        selfBundleID: String = Bundle.main.bundleIdentifier ?? ""
    ) {
        self.attributedInputProcesses = attributedInputProcesses
        self.runningApps = runningApps
        self.activeBrowserURL = activeBrowserURL
        self.calendarEvent = calendarEvent
        self.selfBundleID = selfBundleID
    }
}

struct MeetingDetection: Equatable, Sendable {
    let sourceID: String
    let appName: String
    let meetingTitle: String?
    let calendarEventID: String?
    let attendees: [String]
}

enum MeetingDetector {
    static let dedicatedApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "us.zoom.ZoomPhone": "Zoom Phone",
        "com.apple.FaceTime": "FaceTime",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.webex.meetingmanager": "Webex",
        "com.cisco.webexmeetingsapp": "Webex",
    ]

    static let weakDedicatedApps: [String: String] = [
        "com.tinyspeck.slackmacgap": "Slack",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "com.hnc.Discord": "Discord",
    ]

    static let browserApps: [String: String] = [
        "com.apple.Safari": "Safari",
        "com.google.Chrome": "Chrome",
        "company.thebrowser.Browser": "Arc",
        "com.brave.Browser": "Brave",
        "com.microsoft.edgemac": "Edge",
    ]

    static func evaluate(_ signals: MeetingSignals) -> MeetingDetection? {
        let excluded = signals.selfBundleID.lowercased()
        let activeInputs = signals.attributedInputProcesses.filter {
            $0.isRunningInput && $0.bundleID.lowercased() != excluded
        }

        if let dedicated = activeInputs.first(where: { dedicatedApps[$0.bundleID] != nil }) {
            let name = dedicatedApps[dedicated.bundleID] ?? dedicated.appName
            return MeetingDetection(
                sourceID: dedicated.bundleID,
                appName: name,
                meetingTitle: signals.calendarEvent?.title,
                calendarEventID: signals.calendarEvent?.eventID,
                attendees: signals.calendarEvent?.attendees ?? []
            )
        }

        if let weak = activeInputs.first(where: { weakDedicatedApps[$0.bundleID] != nil }) {
            let name = weakDedicatedApps[weak.bundleID] ?? weak.appName
            return MeetingDetection(
                sourceID: weak.bundleID,
                appName: name,
                meetingTitle: signals.calendarEvent?.title,
                calendarEventID: signals.calendarEvent?.eventID,
                attendees: signals.calendarEvent?.attendees ?? []
            )
        }

        if let browser = activeInputs.first(where: { browserApps[$0.bundleID] != nil }) {
            let platformURLMatch = signals.activeBrowserURL.map { MeetingPlatform.classify($0) != .generic } ?? false
            let calendarMatch = signals.calendarEvent?.hasJoinURL == true
            guard platformURLMatch || calendarMatch else { return nil }
            let name = browserApps[browser.bundleID] ?? browser.appName
            return MeetingDetection(
                sourceID: browser.bundleID,
                appName: name,
                meetingTitle: signals.calendarEvent?.title,
                calendarEventID: signals.calendarEvent?.eventID,
                attendees: signals.calendarEvent?.attendees ?? []
            )
        }

        return nil
    }
}

struct MeetingPromptStateMachine: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case none
        case show(MeetingDetection)
        case hide
    }

    let requiredConsecutivePolls: Int
    let dismissalCooldownSeconds: TimeInterval

    private var candidateKey: String?
    private var consecutiveMatches = 0
    private(set) var visibleDetection: MeetingDetection?
    private var dismissedUntil: [String: Date] = [:]

    init(requiredConsecutivePolls: Int = 2, dismissalCooldownSeconds: TimeInterval = 20 * 60) {
        self.requiredConsecutivePolls = max(1, requiredConsecutivePolls)
        self.dismissalCooldownSeconds = dismissalCooldownSeconds
    }

    mutating func evaluate(
        detection: MeetingDetection?,
        enabled: Bool,
        isRecording: Bool,
        now: Date
    ) -> Action {
        dismissedUntil = dismissedUntil.filter { $0.value > now }

        guard enabled, !isRecording else {
            candidateKey = nil
            consecutiveMatches = 0
            if visibleDetection != nil {
                visibleDetection = nil
                return .hide
            }
            return .none
        }

        guard let detection else {
            candidateKey = nil
            consecutiveMatches = 0
            if visibleDetection != nil {
                visibleDetection = nil
                return .hide
            }
            return .none
        }

        let dismissalKeys = Self.dismissalKeys(for: detection)
        if dismissalKeys.contains(where: { dismissedUntil[$0].map { $0 > now } ?? false }) {
            candidateKey = nil
            consecutiveMatches = 0
            if visibleDetection != nil {
                visibleDetection = nil
                return .hide
            }
            return .none
        }

        let key = dismissalKeys.joined(separator: "|")
        if candidateKey == key {
            consecutiveMatches += 1
        } else {
            candidateKey = key
            consecutiveMatches = 1
        }

        if let current = visibleDetection, Self.dismissalKeys(for: current) == dismissalKeys {
            if current != detection {
                visibleDetection = detection
                return .show(detection)
            }
            return .none
        }

        guard consecutiveMatches >= requiredConsecutivePolls else { return .none }
        visibleDetection = detection
        return .show(detection)
    }

    mutating func dismiss(at now: Date) {
        guard let visible = visibleDetection else { return }
        let until = now.addingTimeInterval(dismissalCooldownSeconds)
        for key in Self.dismissalKeys(for: visible) {
            dismissedUntil[key] = until
        }
        visibleDetection = nil
        candidateKey = nil
        consecutiveMatches = 0
    }

    private static func dismissalKeys(for detection: MeetingDetection) -> [String] {
        var keys = [detection.sourceID]
        if let eventID = detection.calendarEventID, !eventID.isEmpty {
            keys.append("event:\(eventID)")
        }
        return keys
    }
}

enum MeetingRecordingOrigin: Equatable, Sendable {
    case manual
    case detectedPrompt
    case calendarPrompt

    var supportsAutoStopPrompt: Bool {
        switch self {
        case .manual: return false
        case .detectedPrompt, .calendarPrompt: return true
        }
    }
}

enum MeetingLidStopPolicy {
    static func shouldStop(lidClosed: Bool, hasActiveExternalDisplay: Bool?) -> Bool {
        lidClosed && hasActiveExternalDisplay == false
    }
}

struct MeetingClamshellMicWarningState: Equatable, Sendable {
    private(set) var hasWarned = false

    mutating func update(lidClosed: Bool, effectiveInputIsBuiltIn: Bool?) -> Bool {
        guard lidClosed else {
            hasWarned = false
            return false
        }
        guard effectiveInputIsBuiltIn == true, !hasWarned else { return false }
        hasWarned = true
        return true
    }
}

struct MeetingAutoStopState: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case none
        case promptStop(countdownSeconds: Int)
        case hidePrompt
    }

    static let quietThresholdSeconds: TimeInterval = 45
    static let promptCountdownSeconds = 30

    private var quietSince: Date?
    private(set) var promptShown = false

    mutating func evaluate(
        origin: MeetingRecordingOrigin,
        callProcessActive: Bool,
        audioActive: Bool,
        now: Date
    ) -> Action {
        guard origin.supportsAutoStopPrompt else {
            quietSince = nil
            if promptShown {
                promptShown = false
                return .hidePrompt
            }
            return .none
        }

        if callProcessActive || audioActive {
            quietSince = nil
            if promptShown {
                promptShown = false
                return .hidePrompt
            }
            return .none
        }

        if quietSince == nil {
            quietSince = now
            return .none
        }

        guard let quietSince, !promptShown else { return .none }
        if now.timeIntervalSince(quietSince) >= Self.quietThresholdSeconds {
            promptShown = true
            return .promptStop(countdownSeconds: Self.promptCountdownSeconds)
        }
        return .none
    }

    mutating func reset() {
        quietSince = nil
        promptShown = false
    }
}

#if os(macOS)
import AppKit
import CoreAudio

final class AudioProcessAttributionCollector: @unchecked Sendable {
    func activeInputProcesses() -> [AttributedAudioProcess] {
        processObjectIDs().compactMap { objectID in
            guard boolProperty(kAudioProcessPropertyIsRunningInput, objectID: objectID) else {
                return nil
            }
            guard let pid = pidProperty(objectID: objectID), pid > 0 else {
                return nil
            }
            let runningApp = NSRunningApplication(processIdentifier: pid)
            let bundleID = stringProperty(kAudioProcessPropertyBundleID, objectID: objectID)
                ?? runningApp?.bundleIdentifier
                ?? "pid.\(pid)"
            let appName = runningApp?.localizedName
                ?? MeetingDetector.dedicatedApps[bundleID]
                ?? MeetingDetector.weakDedicatedApps[bundleID]
                ?? MeetingDetector.browserApps[bundleID]
                ?? bundleID
            let isOutput = boolProperty(kAudioProcessPropertyIsRunningOutput, objectID: objectID)
            return AttributedAudioProcess(
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                isRunningInput: true,
                isRunningOutput: isOutput
            )
        }
    }

    private func processObjectIDs() -> [AudioObjectID] {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.filter { $0 != AudioObjectID(kAudioObjectUnknown) }
    }

    private func pidProperty(objectID: AudioObjectID) -> pid_t? {
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid)
        return status == noErr ? pid : nil
    }

    private func boolProperty(_ selector: AudioObjectPropertySelector, objectID: AudioObjectID) -> Bool {
        var flag: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &flag)
        return status == noErr && flag != 0
    }

    private func stringProperty(_ selector: AudioObjectPropertySelector, objectID: AudioObjectID) -> String? {
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &unmanaged) == noErr,
              let value = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }
}
#endif
#endif
