#if !BANANA_PUBLIC
import Foundation

struct MailInviteReply: Equatable, Sendable {
    var attendee: MailInviteParty
    var organizer: MailInviteParty
    var subject: String
    var note: String
    var calendar: String
    var copy: Data?

    init?(invite: MailInvite, me: Set<String>, response: GoogleCalendarRSVP, at stamp: Date) {
        guard invite.method == .request, let attendee = invite.attendee(among: me), let organizer = invite.organizer else { return nil }
        self.attendee = attendee
        self.organizer = organizer
        let title = invite.summary ?? ""
        subject = Self.subjectPrefix(response) + (title.isEmpty ? "Invitation" : title)
        note = "\(attendee.name ?? attendee.address) \(Self.verb(response)) this invitation."
        calendar = Self.calendar(invite: invite, attendee: attendee, organizer: organizer, response: response, stamp: stamp)
        copy = Self.copy(invite: invite, attendee: attendee, organizer: organizer, response: response)
    }

    static func partStat(_ response: GoogleCalendarRSVP) -> String {
        switch response {
        case .accepted: "ACCEPTED"
        case .declined: "DECLINED"
        case .tentative: "TENTATIVE"
        }
    }

    private static func subjectPrefix(_ response: GoogleCalendarRSVP) -> String {
        switch response {
        case .accepted: "Accepted: "
        case .declined: "Declined: "
        case .tentative: "Tentative: "
        }
    }

    private static func verb(_ response: GoogleCalendarRSVP) -> String {
        switch response {
        case .accepted: "has accepted"
        case .declined: "has declined"
        case .tentative: "has tentatively accepted"
        }
    }

    private static func calendar(invite: MailInvite, attendee: MailInviteParty, organizer: MailInviteParty,
                                 response: GoogleCalendarRSVP, stamp: Date) -> String {
        var lines = [
            "BEGIN:VCALENDAR",
            "PRODID:-//Banana//Banana//EN",
            "VERSION:2.0",
            "CALSCALE:GREGORIAN",
            "METHOD:REPLY",
            "BEGIN:VEVENT",
            "UID:" + invite.uid,
        ]
        if let recurrenceID = invite.recurrenceID { lines.append(recurrenceID) }
        lines.append("SEQUENCE:\(invite.sequence)")
        lines.append("DTSTAMP:" + utc(stamp))
        if let start = invite.start {
            lines.append(dateLine("DTSTART", start, allDay: invite.isAllDay))
            if let end = invite.end { lines.append(dateLine("DTEND", end, allDay: invite.isAllDay)) }
        }
        if let summary = invite.summary, !summary.isEmpty { lines.append("SUMMARY:" + escapeText(summary)) }
        lines.append("ORGANIZER" + nameParameter(organizer.name) + ":mailto:" + organizer.address)
        lines.append("ATTENDEE" + nameParameter(attendee.name) + ";PARTSTAT=" + partStat(response) + ":mailto:" + attendee.address)
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func copy(invite: MailInvite, attendee: MailInviteParty, organizer: MailInviteParty,
                             response: GoogleCalendarRSVP) -> Data? {
        guard invite.recurrenceID == nil, let start = invite.start else { return nil }
        let end = invite.end ?? (invite.isAllDay ? start.addingTimeInterval(86_400) : start)
        func when(_ date: Date) -> [String: String] {
            if invite.isAllDay { return ["date": day(date)] }
            var value = ["dateTime": iso(date)]
            if let zone = invite.timeZone { value["timeZone"] = zone }
            return value
        }
        let mine = attendee.address.lowercased()
        let attendees: [[String: String]] = invite.attendees.map { party in
            var entry = ["email": party.address,
                         "responseStatus": party.address.lowercased() == mine ? response.rawValue : googleStatus(party.status)]
            if let name = party.name { entry["displayName"] = name }
            return entry
        }
        var organizerEntry = ["email": organizer.address]
        if let name = organizer.name { organizerEntry["displayName"] = name }
        var body: [String: Any] = [
            "iCalUID": invite.uid,
            "start": when(start),
            "end": when(end),
            "sequence": invite.sequence,
            "organizer": organizerEntry,
            "attendees": attendees,
            "extendedProperties": ["private": [MailInviteEvent.copyMarker: attendee.address]],
        ]
        if let summary = invite.summary { body["summary"] = summary }
        if let location = invite.location { body["location"] = location }
        if let notes = invite.notes { body["description"] = notes }
        if !invite.recurrence.isEmpty { body["recurrence"] = invite.recurrence }
        return try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }

    private static func googleStatus(_ partStat: String?) -> String {
        switch partStat?.uppercased() {
        case "ACCEPTED": "accepted"
        case "DECLINED": "declined"
        case "TENTATIVE": "tentative"
        default: "needsAction"
        }
    }

    private static func dateLine(_ name: String, _ date: Date, allDay: Bool) -> String {
        allDay ? name + ";VALUE=DATE:" + day(date).replacingOccurrences(of: "-", with: "") : name + ":" + utc(date)
    }

    private static func nameParameter(_ name: String?) -> String {
        guard let name else { return "" }
        let clean = String(name.unicodeScalars.filter { $0 != "\"" && !CharacterSet.controlCharacters.contains($0) })
        guard !clean.isEmpty else { return "" }
        return clean.contains(where: { ":;,".contains($0) }) ? ";CN=\"" + clean + "\"" : ";CN=" + clean
    }

    private static func escapeText(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func fold(_ line: String) -> String {
        var result = "", width = 0
        for character in line {
            let size = String(character).utf8.count
            if width + size > 75 {
                result += "\r\n "
                width = 1
            }
            result.append(character)
            width += size
        }
        return result
    }

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter
    }

    private static func utc(_ date: Date) -> String {
        formatter("yyyyMMdd'T'HHmmss'Z'", TimeZone(secondsFromGMT: 0)!).string(from: date)
    }

    private static func iso(_ date: Date) -> String {
        formatter("yyyy-MM-dd'T'HH:mm:ss'Z'", TimeZone(secondsFromGMT: 0)!).string(from: date)
    }

    private static func day(_ date: Date) -> String {
        formatter("yyyy-MM-dd", .current).string(from: date)
    }
}

extension CalendarChange.Invitation {
    init?(account: String, invite: MailInvite, me: Set<String>, response: GoogleCalendarRSVP, at stamp: Date) {
        guard let reply = MailInviteReply(invite: invite, me: me.union([account]), response: response, at: stamp) else { return nil }
        self.init(account: account.lowercased(), uid: invite.uid, title: invite.summary ?? "", response: response,
                  attendee: reply.attendee.address, organizer: reply.organizer.address, organizerName: reply.organizer.name,
                  subject: reply.subject, note: reply.note, calendar: reply.calendar, copy: reply.copy)
    }
}
#endif
