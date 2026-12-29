import CoreGraphics
import Foundation

enum OnboardingStep: String, Equatable, CaseIterable {
    case welcome
    case connect
    case modules
    case wake
    case windDown
    case calendars
    case copies
    case done
}

enum OnboardingFlow {
    static func showsFirstRun(completed: Bool) -> Bool { !completed }

    struct Situation: Equatable {
        var accounts = 0
        var copiesSettled = false
        var ownsWritableCalendar = false
        var offersModules = true
    }

    static func asksAboutCopies(_ situation: Situation) -> Bool {
        situation.accounts > 0 && situation.ownsWritableCalendar && !situation.copiesSettled
    }

    static func next(after step: OnboardingStep, in situation: Situation) -> OnboardingStep? {
        switch step {
        case .welcome: return .connect
        case .connect: return situation.offersModules ? .modules : .wake
        case .modules: return .wake
        case .wake: return .windDown
        case .windDown: return situation.accounts > 0 ? .calendars : nil
        case .calendars: return asksAboutCopies(situation) ? .copies : .done
        case .copies: return .done
        case .done: return nil
        }
    }

    static func previous(before step: OnboardingStep, in situation: Situation = Situation()) -> OnboardingStep? {
        switch step {
        case .welcome, .done: nil
        case .connect: .welcome
        case .modules: .connect
        case .wake: situation.offersModules ? .modules : .connect
        case .windDown: .wake
        case .calendars: .windDown
        case .copies: .calendars
        }
    }

    static func resume(_ saved: OnboardingStep?, in situation: Situation) -> OnboardingStep {
        guard let saved else { return .welcome }
        switch saved {
        case .calendars, .done: return situation.accounts > 0 ? saved : .connect
        case .modules: return situation.offersModules ? saved : .wake
        case .copies:
            if situation.accounts == 0 { return .connect }
            return asksAboutCopies(situation) ? .copies : .done
        default: return saved
        }
    }
}

enum ReturningPerson {
    static func isKnown(devicesOnAccount: Int?) -> Bool { (devicesOnAccount ?? 0) > 1 }
}

struct CalendarChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let account: String
    let isOwner: Bool
    let colorHex: String?
    var shown: Bool
    var busy: Bool

    var infoID: String { GoogleCalendarIDs.calendarInfoID(id) }
}

enum CalendarChoices {
    static func rows(_ calendars: [GoogleCalendar], settings: SmartScheduleSettings) -> [CalendarChoice] {
        calendars.filter { !$0.isDeleted && !$0.isHidden }
            .map { calendar in
                let shown = !settings.excludedCalendarIDs.contains(GoogleCalendarIDs.calendarInfoID(calendar.id))
                let blocks = calendar.blocksTime(overrides: settings.calendarBlockingOverrides)
                return CalendarChoice(id: calendar.id, title: calendar.displayTitle, account: calendar.accountEmail,
                                      isOwner: calendar.isOwnedByAccount, colorHex: calendar.backgroundColor,
                                      shown: shown, busy: shown && blocks)
            }
            .sorted {
                if $0.isOwner != $1.isOwner { return $0.isOwner }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    static func setShown(_ shown: Bool, for choice: CalendarChoice, in settings: inout SmartScheduleSettings) {
        if shown { settings.excludedCalendarIDs.remove(choice.infoID) } else { settings.excludedCalendarIDs.insert(choice.infoID) }
    }

    static func setBusy(_ busy: Bool, for choice: CalendarChoice, in settings: inout SmartScheduleSettings) {
        if busy { setShown(true, for: choice, in: &settings) }
        settings.calendarBlockingOverrides[choice.id] = busy
    }
}

struct OnboardingReceipt: Equatable {
    enum Copies: Equatable {
        case off
        case on(count: Int?, to: [String])
    }

    var calendar: [String]
    var email: EmailSetup.Outcome?
    var shown: [String]
    var busy: [String]
    var copies: Copies
    var calendarsDeferred: Bool

    init(choices: [CalendarChoice], copies: Copies, accounts: [String] = [],
         email: EmailSetup.Outcome? = nil, calendarsDeferred: Bool = false) {
        calendar = accounts
        self.email = email
        shown = calendarsDeferred ? [] : choices.filter(\.shown).map(\.title)
        busy = calendarsDeferred ? [] : choices.filter(\.busy).map(\.title)
        self.copies = copies
        self.calendarsDeferred = calendarsDeferred
    }

    var calendarLine: String { Self.line(calendar) }
    var shownLine: String { calendarsDeferred ? "Set up later" : Self.line(shown) }
    var busyLine: String { calendarsDeferred ? "Set up later" : Self.line(busy) }
    var emailLine: String? {
        switch email {
        case .none, .off(.notInBuild): nil
        case .on: "Connected"
        case .off(.eligibilityUnknown): "Setting up"
        case .off(.notEligible): "Unavailable"
        case .off(.notGranted): "Not connected"
        }
    }

    static func line(_ names: [String]) -> String {
        names.isEmpty ? "None" : names.joined(separator: ", ")
    }

    var copiesLine: String {
        switch copies {
        case .off: "Off"
        case .on(let count?, let to) where !to.isEmpty: "\(count) on \(Self.line(to))"
        case .on: "On"
        }
    }
}

enum TimeTicks {
    static let step = 15

    static func around(_ minutes: Int, in range: ClosedRange<Int>) -> [Int] {
        let snapped = (minutes / step) * step
        let lowest = range.lowerBound + ((range.lowerBound % step == 0) ? 0 : step - range.lowerBound % step)
        let highest = range.upperBound - range.upperBound % step
        let first = min(max(snapped - 2 * step, lowest), max(lowest, highest - 4 * step))
        return stride(from: first, through: min(first + 4 * step, highest), by: step).map { $0 }
    }
}

struct DayAnchors: Equatable {
    var wakeMinutes = 6 * 60 + 30
    var windDownMinutes = 21 * 60

    static let wakeRange = 3 * 60 ... 12 * 60
    static let windDownRange = 17 * 60 ... 23 * 60 + 59

    enum Kind { case wake, windDown, other }
    func time(for kind: Kind) -> (hour: Int, minute: Int)? {
        switch kind {
        case .wake: (wakeMinutes / 60, wakeMinutes % 60)
        case .windDown: (windDownMinutes / 60, windDownMinutes % 60)
        case .other: nil
        }
    }

    var clamped: DayAnchors {
        DayAnchors(wakeMinutes: min(max(wakeMinutes, Self.wakeRange.lowerBound), Self.wakeRange.upperBound),
                   windDownMinutes: min(max(windDownMinutes, Self.windDownRange.lowerBound), Self.windDownRange.upperBound))
    }
}

enum EmailSetup {
    static func signInRequest(inBuild: Bool) -> GoogleScopes.SignInRequest {
        inBuild ? .calendarAndEmail : .calendarOnly
    }

    enum Outcome: Equatable {
        case on
        case off(Reason)
    }

    enum Reason: Equatable {
        case notInBuild
        case notGranted
        case notEligible
        case eligibilityUnknown
    }

    static func outcome(inBuild: Bool, gmailGranted: Bool, eligible: Bool?) -> Outcome {
        guard inBuild else { return .off(.notInBuild) }
        guard gmailGranted else { return .off(.notGranted) }
        switch eligible {
        case true?: return .on
        case false?: return .off(.notEligible)
        case nil: return .off(.eligibilityUnknown)
        }
    }
}

enum ConnectAttempt: Equatable {
    case connected
    case cancelled
    case failed(String)

    var problem: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

enum OnboardingCalendarLoadState: Equatable {
    case loading
    case loaded
    case empty
    case failed(String)

    var canContinue: Bool {
        switch self {
        case .loaded, .empty: true
        case .loading, .failed: false
        }
    }

    var canDefer: Bool {
        if case .failed = self { return true }
        return false
    }
}

struct OnboardingCalendarLoadMachine: Equatable {
    private(set) var state: OnboardingCalendarLoadState = .loading

    mutating func startLoading() {
        state = .loading
    }

    mutating func finish(visibleCount: Int, error: String?, unreadable: Bool = false) {
        if visibleCount > 0 {
            state = .loaded
        } else if let error = error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            state = .failed(error)
        } else if unreadable {
            state = .failed("Calendars couldn\u{2019}t be loaded.")
        } else {
            state = .empty
        }
    }
}

enum FirstRunFit {
    struct Art: Equatable {
        let scale: CGFloat
        let width: CGFloat

        var drawnWidth: CGFloat? { scale < 1 && width > 0 ? width * scale : nil }
        var sideRoom: CGFloat { drawnWidth.map { (width - $0) / 2 } ?? 0 }
    }

    static let artScales: [CGFloat] = [1, 0.85, 0.7]
}

enum FirstRunArt {
    struct Scene: Equatable {
        let top: CGFloat
        let bottom: CGFloat
        let mascot: CGRect
        var drawnAbove: [CGRect] = []
        var ground: CGRect? = nil

        var groundInsideWidth: Bool {
            guard let ground else { return true }
            return ground.minX >= 0 && ground.maxX <= 1024
        }

        var coveredArea: CGFloat {
            drawnAbove.reduce(0) { total, frame in
                let overlap = frame.intersection(mascot)
                return total + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
        }

        var mascotInsideCanvas: Bool {
            mascot.minX >= 0 && mascot.maxX <= 1024 && mascot.minY >= top && mascot.maxY <= bottom
        }
    }

    static func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static let welcome = Scene(top: 400, bottom: 990, mascot: rect(597, 490, 991, 950))
    static let modules = Scene(top: 270, bottom: 530, mascot: rect(800, 285, 1015, 510), ground: rect(712, 420, 1006, 560))
    static let wake = Scene(top: 790, bottom: 1200, mascot: rect(127, 810, 482, 1185))
    static let windDown = Scene(top: 760, bottom: 1240, mascot: rect(612, 820, 912, 1145))
    static let connect = Scene(top: 440, bottom: 1000, mascot: rect(733, 672, 1008, 985))
    static let calendars = Scene(top: 400, bottom: 960, mascot: rect(50, 620, 365, 945))
    static let copies = Scene(top: 230, bottom: 1000, mascot: rect(667, 240, 975, 525))
    static let done = Scene(top: 230, bottom: 880, mascot: rect(537, 449, 902, 821))

    static let all: [(String, Scene)] = [("welcome", welcome), ("modules", modules), ("wake", wake),
                                         ("windDown", windDown), ("connect", connect), ("calendars", calendars),
                                         ("copies", copies), ("done", done)]
}
