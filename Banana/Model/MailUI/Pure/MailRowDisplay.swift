#if !BANANA_PUBLIC
import Foundation

struct MailRowDisplay: Equatable, Sendable {
    var who: String
    var face: MailFace?
    var count: Int?
    var chatUnreadCount: Int?
    var subject: String
    var subjectIsPlaceholder: Bool
    var snippet: String
    var date: String
    var isUnread: Bool
    var isStarred: Bool
    var hasAttachment: Bool
    var isInvitation: Bool
    var draft: String?
    var showsDraftPrefix: Bool
    var isAIDraft: Bool
    var isSending: Bool
    var scheduled: String?
    var isLate: Bool
    var isKeptAfterRemoval: Bool

    func listPortrait(accessibilityText: Bool, isChat: Bool) -> MailFace? {
        accessibilityText ? nil : face
    }

    var statusCount: Int {
        (hasAttachment ? 1 : 0) + (isInvitation ? 1 : 0) + (isStarred ? 1 : 0)
    }

    init(_ row: MailRow, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        self.init(row, dates: MailDateText.Rows(now: now, calendar: calendar, locale: locale))
    }

    init(_ row: MailRow, dates: MailDateText.Rows, inDrafts: Bool = false) {
        var who = Self.who(for: row)
        if who.isEmpty {
            if case .draft? = row.reason { who = "No recipient" } else { who = "Unknown sender" }
        }
        self.who = who
        face = MailFace.of(row.people)
        count = !row.id.isWhatsApp && row.messageCount >= 2 ? row.messageCount : nil
        chatUnreadCount = row.id.isWhatsApp && row.isUnread ? row.chatUnreadCount.flatMap { $0 > 1 ? $0 : nil } : nil
        let cleaned = row.id.isWhatsApp ? "" : MailToastText.cleanSubject(row.subject)
        subject = cleaned
        subjectIsPlaceholder = !row.id.isWhatsApp && cleaned == "(no subject)"
        snippet = row.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !subjectIsPlaceholder, !cleaned.isEmpty, snippet == cleaned { snippet = "" }
        date = dates.string(for: row.date)
        isUnread = row.isUnread
        isStarred = row.isStarred
        hasAttachment = row.hasAttachment
        isInvitation = row.isInvitation
        if case .keptAfterRemoval? = row.reason { isKeptAfterRemoval = true } else { isKeptAfterRemoval = false }
        switch row.reason {
        case .draft(let firstLine, let isAI)?:
            draft = firstLine
            isAIDraft = isAI
        default:
            draft = nil
            isAIDraft = false
        }
        showsDraftPrefix = draft != nil && (!inDrafts || row.id.isWhatsApp)
        if case .held? = row.reason { isSending = true } else { isSending = false }
        if case .scheduled(let at, _, let late)? = row.reason {
            scheduled = late ? MailScheduleCopy.late(at, now: dates.now, calendar: dates.calendar, locale: dates.locale)
                : MailScheduleCopy.scheduled(at, now: dates.now, calendar: dates.calendar, locale: dates.locale)
            isLate = late
        } else {
            scheduled = nil
            isLate = false
        }
    }

    static func who(for row: MailRow) -> String {
        let people = row.people
        guard !people.isEmpty else { return "" }
        if people.count == 1 {
            let only = people[0]
            let name = only.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return only.isMe ? "me" : (name.flatMap { $0.isEmpty ? nil : $0 } ?? (only.address.isEmpty ? "Unknown sender" : only.address))
        }
        let names = people.map(shortName)
        if names.count <= 3 { return names.joined(separator: ", ") }
        return "\(names[0]) \u{2026} " + names.suffix(2).joined(separator: ", ")
    }

    private static func shortName(_ person: MailPerson) -> String {
        if person.isMe { return "me" }
        guard let name = person.name, let first = name.split(separator: " ").first else {
            return person.address.isEmpty ? "Unknown sender" : person.address
        }
        return String(first)
    }
}

enum MailDateText {

    static func row(_ date: Date, now: Date, calendar: Calendar = .current,
                    locale: Locale = .current) -> String {
        Rows(now: now, calendar: calendar, locale: locale).string(for: date)
    }

    final class Rows {
        let now: Date
        let calendar: Calendar
        let locale: Locale

        init(now: Date, calendar: Calendar = .current, locale: Locale = .current) {
            self.now = now
            self.calendar = calendar
            self.locale = locale
        }

        private lazy var today = calendar.startOfDay(for: now)
        private lazy var currentYear = calendar.component(.year, from: now)
        private lazy var time = MailDateText.formatter("jmm", calendar: calendar, locale: locale)
        private lazy var weekday = MailDateText.formatter("EEE", calendar: calendar, locale: locale)
        private lazy var dayMonth = MailDateText.formatter("dMMM", calendar: calendar, locale: locale)
        private lazy var dayMonthYear = MailDateText.formatter("dMMMyyyy", calendar: calendar, locale: locale)
        private lazy var yesterday: String = {
            let relative = RelativeDateTimeFormatter()
            relative.locale = locale
            relative.calendar = calendar
            relative.dateTimeStyle = .named
            relative.formattingContext = .beginningOfSentence
            return relative.localizedString(from: DateComponents(day: -1))
        }()

        func string(for date: Date) -> String {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
            switch days {
            case ..<1: return time.string(from: date)
            case 1: return yesterday
            case 2...6: return weekday.string(from: date)
            default: return day(for: date)
            }
        }

        func day(for date: Date) -> String {
            let sameYear = calendar.component(.year, from: date) == currentYear
            return (sameYear ? dayMonth : dayMonthYear).string(from: date)
        }
    }

    static func day(_ date: Date, now: Date, calendar: Calendar = .current,
                    locale: Locale = .current) -> String {
        Rows(now: now, calendar: calendar, locale: locale).day(for: date)
    }

    static func full(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        fullFormatter(calendar: calendar, locale: locale).string(from: date)
    }

    static func fullFormatter(calendar: Calendar = .current, locale: Locale = .current) -> DateFormatter {
        formatter("EEEdMMMjmm", calendar: calendar, locale: locale)
    }

    private static func formatter(_ template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}

#endif
