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
        let title = Self.oneLine(invite.summary ?? "")
        subject = Self.subjectPrefix(response) + (title.isEmpty ? "Invitation" : title)
        let name = Self.oneLine(attendee.name ?? "")
        note = "\(name.isEmpty ? attendee.address : name) \(Self.verb(response)) this invitation."
        calendar = Self.calendar(invite: invite, attendee: attendee, organizer: organizer, response: response, stamp: stamp)
        copy = Self.copy(invite: invite, attendee: attendee, organizer: organizer, response: response)
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.unicodeScalars.allSatisfy(CharacterSet.controlCharacters.contains) })
            .joined(separator: " ")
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
        if invite.isAllDay, let day = invite.startDay {
            lines.append("DTSTART;VALUE=DATE:" + day)
            if let end = invite.endDay { lines.append("DTEND;VALUE=DATE:" + end) }
        } else if !invite.isAllDay, !invite.timesUncertain, let start = invite.start {
            lines.append("DTSTART:" + utc(start))
            if let end = invite.end { lines.append("DTEND:" + utc(end)) }
        }
        if let summary = invite.summary, !summary.isEmpty { lines.append("SUMMARY:" + escapeText(summary)) }
        lines.append("ORGANIZER" + nameParameter(organizer.name) + ":mailto:" + organizer.address)
        lines.append("ATTENDEE" + nameParameter(attendee.name) + ";PARTSTAT=" + partStat(response) + ":mailto:" + attendee.address)
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func copy(invite: MailInvite, attendee: MailInviteParty, organizer: MailInviteParty,
                             response: GoogleCalendarRSVP) -> Data? {
        let recurrenceReadable = invite.recurrence.allSatisfy { line in
            guard let tzid = ICSContentLine(line)?.parameters["TZID"] else { return true }
            return TimeZone(identifier: tzid) != nil
        }
        guard invite.recurrenceID == nil, !invite.timesUncertain, recurrenceReadable,
              invite.isAllDay || invite.recurrence.isEmpty || invite.timeZone != nil else { return nil }
        let start: [String: String], end: [String: String]
        if invite.isAllDay {
            guard let first = invite.startDay.flatMap(day), let last = invite.endDay.flatMap(day) ?? nextDay(first) else { return nil }
            start = ["date": first]
            end = ["date": last]
        } else {
            guard let from = invite.start else { return nil }
            func when(_ date: Date) -> [String: String] {
                var value = ["dateTime": iso(date)]
                if let zone = invite.timeZone { value["timeZone"] = zone }
                return value
            }
            start = when(from)
            end = when(invite.end ?? from)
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
            "start": start,
            "end": end,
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

    private static func nameParameter(_ name: String?) -> String {
        guard let name else { return "" }
        let clean = oneLine(name).filter { $0 != "\"" }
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

    private static func day(_ compact: String) -> String? {
        guard compact.count == 8, compact.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(compact.prefix(4)) + "-" + String(compact.dropFirst(4).prefix(2)) + "-" + String(compact.suffix(2))
    }

    private static func nextDay(_ day: String) -> String? {
        let calendar = ICSZoneRules.utcCalendar
        let format = formatter("yyyy-MM-dd", TimeZone(secondsFromGMT: 0)!)
        return format.date(from: day).flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }.map(format.string(from:))
    }
}

extension CalendarChange.Invitation {
    init?(account: String, invite: MailInvite, me: Set<String>, response: GoogleCalendarRSVP, at stamp: Date) {
        guard let reply = MailInviteReply(invite: invite, me: me.union([account]), response: response, at: stamp) else { return nil }
        let organizerName = reply.organizer.name.map(MailInviteReply.oneLine).flatMap { $0.isEmpty ? nil : $0 }
        self.init(account: account.lowercased(), uid: invite.uid, recurrenceID: invite.recurrenceID, sequence: invite.sequence,
                  title: MailInviteReply.oneLine(invite.summary ?? ""), response: response,
                  attendee: reply.attendee.address, organizer: reply.organizer.address, organizerName: organizerName,
                  subject: reply.subject, note: reply.note, calendar: reply.calendar, copy: reply.copy)
    }
}
#endif
