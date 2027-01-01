import Foundation

enum MacCalendarAction: Equatable, Hashable, Sendable {
    case today, nextPeriod, previousPeriod, pickDate
    case goTo(Date)
    case dayView, weekView, span(Int)
    case newEvent, newTask, refresh, shareAvailability
    case nextEvent, previousEvent, closeInspector
    case respond(GoogleCalendarRSVP)
    case joinNextMeeting
}

struct MacKeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let command = Self(rawValue: 1 << 0)
    static let shift = Self(rawValue: 1 << 1)
    static let option = Self(rawValue: 1 << 2)
    static let control = Self(rawValue: 1 << 3)

    var symbols: String {
        var result = ""
        if contains(.control) { result.append("⌃") }
        if contains(.option) { result.append("⌥") }
        if contains(.shift) { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        return result
    }
}

enum MacKeyInput: Equatable, Hashable, Sendable {
    case character(Character)
    case leftArrow
    case rightArrow
    case escape

    var display: String {
        switch self {
        case .character(let character): String(character).uppercased()
        case .leftArrow: "←"
        case .rightArrow: "→"
        case .escape: "Esc"
        }
    }
}

struct MacShortcut: Equatable, Hashable, Sendable {
    let key: MacKeyInput
    let modifiers: MacKeyModifiers

    var display: String {
        modifiers.symbols + key.display
    }
}

struct MacKeyPrefix: Equatable, Hashable, Sendable {
    let key: String
    let at: Date
}

enum MacKeyDecision: Equatable, Sendable {
    case passThrough
    case undoToast
    case delegateToMail
    case openShortcuts
    case calendar(MacCalendarAction)
    case armedPrefix(MacKeyPrefix)
}

struct MacKeyRouter: Equatable, Sendable {
    static let prefixTimeout: TimeInterval = 1.5
    static let barePlanKeys: [String] = [
        "t", "j", "k", "g", "d", "w", "1", "2", "3", "4", "5", "6", "7", "n", "b", "c", "s", "e"
    ]

    var pendingPrefix: MacKeyPrefix?

    mutating func route(
        section: AppSection,
        key: String?,
        isEscape: Bool = false,
        modifiers: MacKeyModifiers = [],
        inTextField: Bool = false,
        isBlockedByWindowOrModal: Bool = false,
        canUndoToast: Bool = false,
        hasOpenInspector: Bool = false,
        mailEnabled: Bool = Self.defaultMailEnabled,
        now: Date = Date()
    ) -> MacKeyDecision {
        let normalizedKey = key?.lowercased()
        if modifiers == .command, normalizedKey == "z", canUndoToast, !inTextField {
            pendingPrefix = nil
            return .undoToast
        }
        guard modifiers.subtracting(.shift).isEmpty else {
            pendingPrefix = nil
            return .passThrough
        }
        guard !inTextField, !isBlockedByWindowOrModal else {
            pendingPrefix = nil
            return .passThrough
        }
        if mailEnabled, section == .mail {
            pendingPrefix = nil
            return .delegateToMail
        }
        if isEscape {
            pendingPrefix = nil
            return hasOpenInspector ? .calendar(.closeInspector) : .passThrough
        }
        guard let normalizedKey, normalizedKey.count == 1 else {
            pendingPrefix = nil
            return .passThrough
        }

        if section == .plan,
           let prefix = pendingPrefix,
           now.timeIntervalSince(prefix.at) < Self.prefixTimeout,
           prefix.key == "e" {
            pendingPrefix = nil
            switch normalizedKey {
            case "y": return .calendar(.respond(.accepted))
            case "n": return .calendar(.respond(.declined))
            case "m": return .calendar(.respond(.tentative))
            default: break
            }
        }
        pendingPrefix = nil

        if normalizedKey == "?" || normalizedKey == "/" {
            return .openShortcuts
        }
        guard section == .plan else { return .passThrough }

        switch normalizedKey {
        case "t": return .calendar(.today)
        case "j": return .calendar(.nextPeriod)
        case "k": return .calendar(.previousPeriod)
        case "g": return .calendar(.pickDate)
        case "d": return .calendar(.dayView)
        case "w": return .calendar(.weekView)
        case "1", "2", "3", "4", "5", "6", "7": return .calendar(.span(Int(normalizedKey) ?? 7))
        case "n": return .calendar(.nextEvent)
        case "b": return .calendar(.previousEvent)
        case "c": return .calendar(.newEvent)
        case "s": return .calendar(.shareAvailability)
        case "e":
            guard hasOpenInspector else { return .passThrough }
            let armed = MacKeyPrefix(key: "e", at: now)
            pendingPrefix = armed
            return .armedPrefix(armed)
        default:
            return .passThrough
        }
    }

    static var defaultMailEnabled: Bool {
        #if BANANA_UNRELEASED
        true
        #else
        false
        #endif
    }
}

enum MacMailKeyDropPolicy {
    static let trackedBareKeys: Set<String> = ["e", "j", "k", "r", "f", "u", "s", "z", "\\", "]"]
    static let typingPauseThreshold: TimeInterval = 0.6

    static func shouldRecord(
        section: AppSection,
        key: String?,
        modifiers: MacKeyModifiers,
        inEditableText: Bool,
        timeSincePreviousKeyDown: TimeInterval?
    ) -> Bool {
        guard section == .mail,
              modifiers.subtracting(.shift).isEmpty,
              let normalized = key?.lowercased(),
              trackedBareKeys.contains(normalized) else {
            return false
        }
        if !inEditableText {
            return true
        }
        guard normalized == "e" else { return false }
        guard let gap = timeSincePreviousKeyDown else { return true }
        return gap >= typingPauseThreshold
    }
}
