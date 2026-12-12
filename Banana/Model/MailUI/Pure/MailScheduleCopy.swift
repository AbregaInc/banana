#if !BANANA_PUBLIC
import Foundation

enum MailScheduleCopy {

    enum Holder: Equatable, Sendable {
        case thisDevice(name: String)

        var phrase: String {
            switch self {
            case .thisDevice(let name): "this \(name)"
            }
        }
    }

    static func pickerNote(holder: Holder, at date: Date?, now: Date, calendar: Calendar = .current,
                           locale: Locale = .current) -> String {
        let who = holder.phrase.prefix(1).uppercased() + holder.phrase.dropFirst()
        let when = date.map { " " + Self.when($0, now: now, calendar: calendar, locale: locale) }
            ?? " at the time you choose,"
        return "\(who) sends it\(when) if Banana is open. If it isn\u{2019}t, the message is late, and waits for you."
    }

    static func marker(when: String, holder: Holder) -> String {
        "Scheduled \u{00B7} \(when) \u{00B7} from \(holder.phrase)"
    }

    static func lateMarker(when: String, holder: Holder) -> String {
        "Not sent yet. It was due \(when) and \(holder.phrase) wasn\u{2019}t running Banana."
    }

    static func when(_ date: Date, now: Date, calendar: Calendar = .current,
                     locale: Locale = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate((0..<7).contains(days) ? "EEEjmm" : "EEEdMMMjmm")
        return formatter.string(from: date)
    }

    static func scheduled(_ date: Date, now: Date, calendar: Calendar = .current,
                          locale: Locale = .current) -> String {
        "Scheduled \u{00B7} " + when(date, now: now, calendar: calendar, locale: locale)
    }

    static func late(_ date: Date, now: Date, calendar: Calendar = .current,
                     locale: Locale = .current) -> String {
        "Was due " + when(date, now: now, calendar: calendar, locale: locale) + " \u{00B7} not sent yet"
    }

    static func sendsAt(_ date: Date, now: Date, calendar: Calendar = .current,
                        locale: Locale = .current) -> String {
        "Sends " + when(date, now: now, calendar: calendar, locale: locale)
    }

    static let schedule = "Schedule"
    static let sendLater = "Send later"
    static let edit = "Edit"
    static let reschedule = "Reschedule"
    static let sendNow = "Send now"
    static let cancel = "Cancel schedule"
    static let keepAsDraft = "Keep as a draft"
    static let clear = "Clear the time"
    static let pickerTitle = "Send later\u{2026}"
    static let pickerPrompt = "Try: fri 9am, in 2 hours, tomorrow 8:30"
    static let inThePast = "That\u{2019}s in the past."

    static func scheduledToast(_ date: Date, now: Date, calendar: Calendar = .current) -> MailToast {
        MailToast(text: "Scheduled for " + when(date, now: now, calendar: calendar), action: .undo)
    }

    static func rescheduledToast(_ date: Date, now: Date, calendar: Calendar = .current) -> MailToast {
        MailToast(text: "Rescheduled for " + when(date, now: now, calendar: calendar), action: .undo)
    }

    static let backToDraft = MailToast(text: "Back to a draft", action: .undo)
    static let keptAsDraft = MailToast(text: "Kept as a draft", action: nil)
    static let timePassed = MailToast(text: "That time has passed. Choose another.", action: nil)
    static let alreadyGone = MailToast(text: "Already sent.", action: nil)

    static let scheduledDescription = "Scheduled"
    static let rescheduledDescription = "Rescheduled"
    static let cancelledDescription = "Back to a draft"
    static let keptDescription = "Kept as a draft"
}

extension MailChoice {
    var draftActionTitle: String? {
        switch self {
        case .keepMine: "Keep mine"
        case .useOther: "Use Gmail's"
        case .keepAsDraft: MailScheduleCopy.keepAsDraft
        case .checkAgain: "Check again"
        default: nil
        }
    }
}
#endif
