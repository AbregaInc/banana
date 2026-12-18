#if !BANANA_PUBLIC
import Foundation
import CryptoKit
import UniformTypeIdentifiers

struct MIMELimits: Sendable {
    var depth = 20
    var parts = 1_000
    var bodyBytes = 2 * 1024 * 1024
}
struct MIMEExtraction: Sendable {
    var structure: MIMEStructure
    var html: String?
    var plain: String?
    var missingBodyPartIDs: [String]
    var bodyTooLarge: Bool
    var malformedBody: Bool
}

extension MIMEStructure {
    var displayAttachments: [Attachment] {
        var seen = Set<String>()
        return attachments.filter { attachment in
            guard attachment.isCalendarFile, let hash = attachment.contentSHA256 else { return true }
            return seen.insert(hash).inserted
        }
    }

    var documents: [Attachment] { displayAttachments.filter { !isBodyImage($0) } }

    func isBodyImage(_ attachment: Attachment) -> Bool {
        attachment.isBodyImage ?? (bodyResourcePartIDs.contains(attachment.partID) && Self.isImage(attachment))
    }

    var bodyResourcePartIDs: Set<String> {
        guard let htmlPartID else { return [] }
        func ancestors(of id: String, in part: Part) -> [Part]? {
            if part.partID == id { return [] }
            for child in part.children {
                if let path = ancestors(of: id, in: child) { return [part] + path }
            }
            return nil
        }
        guard let path = ancestors(of: htmlPartID, in: root) else { return [] }
        let onPath = Set(path.map(\.partID) + [htmlPartID])
        return Set(path.filter { $0.mimeType == "multipart/related" }.flatMap(\.children).map(\.partID).filter { !onPath.contains($0) })
    }

    static func isImage(_ attachment: Attachment) -> Bool {
        let kind = MailAttachmentKind.of(name: attachment.name, mimeType: attachment.mimeType)
        return !kind.isProgram && kind.type?.conforms(to: .image) == true
    }

    static func referencedContentIDs(in html: String) -> Set<String> {
        var found = Set<String>()
        var rest = html[...]
        while let range = rest.range(of: "cid:", options: .caseInsensitive) {
            let tail = rest[range.upperBound...]
            let end = tail.firstIndex { $0 == "\"" || $0 == "'" || $0 == ")" || $0 == ">" || $0.isWhitespace } ?? tail.endIndex
            let id = MailInlinePictures.clean(String(tail[..<end])).lowercased()
            if !id.isEmpty { found.insert(id) }
            rest = tail[end...]
        }
        return found
    }

    mutating func markBodyImages(html: String?) {
        let resources = bodyResourcePartIDs
        let referenced = html.map(Self.referencedContentIDs) ?? []
        for index in attachments.indices {
            let file = attachments[index]
            let placed = file.contentID.map { referenced.contains(MailInlinePictures.clean($0).lowercased()) } ?? false
            attachments[index].isBodyImage = Self.isImage(file) && (placed || resources.contains(file.partID))
        }
    }

    var uncheckedCalendarCopies: [Attachment] {
        let calendars = attachments.filter(\.isCalendarFile)
        guard (2...4).contains(calendars.count), calendars.contains(where: { $0.contentSHA256 == nil }),
              calendars.allSatisfy({ ($0.size ?? -1) >= 0 && ($0.size ?? Int.max) <= 256 * 1024 }) else { return [] }
        return calendars.filter { $0.contentSHA256 == nil }
    }

    static func calendarInvitation(_ data: Data, partID: String) -> Invite? {
        guard data.count <= 256 * 1024, let calendar = String(data: data, encoding: .utf8) else { return nil }
        let unfolded = calendar
            .replacingOccurrences(of: "\r\n ", with: "")
            .replacingOccurrences(of: "\r\n\t", with: "")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
        var item = Invite(partID: partID)
        var components: [String] = []
        var eventStart: Date?
        var eventStartAllDay = false
        var eventEnd: Date?
        var events = 0
        var eventLines: [String] = []
        var attendees: [Invite.Party] = []
        var recurrence: [String] = []

        for rawLine in unfolded.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            let upper = line.uppercased()
            let inFirstEvent = events == 1 && components.contains("VEVENT")
            if upper.hasPrefix("BEGIN:") {
                let name = String(upper.dropFirst(6))
                components.append(name)
                if name == "VEVENT", components.filter({ $0 == "VEVENT" }).count == 1 { events += 1 }
                if events == 1, components.contains("VEVENT") { eventLines.append(line) }
                continue
            }
            if upper.hasPrefix("END:") {
                if inFirstEvent { eventLines.append(line) }
                _ = components.popLast()
                continue
            }
            if inFirstEvent { eventLines.append(line) }
            guard let content = ICSContentLine(line) else { continue }
            let propName = content.name
            let params = content.parameterText
            let rawValue = content.value

            if components == ["VCALENDAR"] || components.isEmpty {
                if propName == "METHOD" {
                    let method = rawValue.trimmingCharacters(in: .whitespaces).uppercased()
                    if !method.isEmpty { item.method = method }
                }
            } else if components.last == "VEVENT", events == 1 {
                switch propName {
                case "UID":
                    if item.uid == nil {
                        let uid = rawValue.trimmingCharacters(in: .whitespaces)
                        if !uid.isEmpty { item.uid = uid }
                    }
                case "SUMMARY":
                    if item.summary == nil {
                        let summary = unescapeICSText(rawValue)
                        if !summary.isEmpty { item.summary = summary }
                    }
                case "COMMENT":
                    if item.comment == nil {
                        let comment = unescapeICSText(rawValue)
                        if !comment.isEmpty { item.comment = comment }
                    }
                case "LOCATION":
                    if item.location == nil {
                        let location = unescapeICSText(rawValue)
                        if !location.isEmpty { item.location = location }
                    }
                case "DESCRIPTION":
                    if item.notes == nil {
                        let notes = unescapeICSText(rawValue)
                        if !notes.isEmpty { item.notes = notes }
                    }
                case "DTSTART":
                    if eventStart == nil {
                        eventStart = parseICSDate(rawValue, params: params)
                        eventStartAllDay = isAllDayICSDate(rawValue, params: params)
                        if !eventStartAllDay, !rawValue.trimmingCharacters(in: .whitespaces).hasSuffix("Z") {
                            item.timeZone = icsTimeZone(params: params)?.identifier
                        } else if !eventStartAllDay {
                            item.timeZone = "UTC"
                        }
                    }
                case "DTEND":
                    if eventEnd == nil { eventEnd = parseICSDate(rawValue, params: params) }
                case "ORGANIZER":
                    if item.organizer == nil { item.organizer = icsParty(content) }
                case "ATTENDEE":
                    if let party = icsParty(content),
                       !attendees.contains(where: { $0.address.lowercased() == party.address.lowercased() }) {
                        attendees.append(party)
                    }
                case "SEQUENCE":
                    if item.sequence == nil { item.sequence = Int(rawValue.trimmingCharacters(in: .whitespaces)) }
                case "DTSTAMP":
                    if item.stamp == nil { item.stamp = rawValue.trimmingCharacters(in: .whitespaces) }
                case "RECURRENCE-ID":
                    if item.recurrenceID == nil, let date = parseICSDate(rawValue, params: params) {
                        item.recurrenceID = isAllDayICSDate(rawValue, params: params)
                            ? "RECURRENCE-ID;VALUE=DATE:" + rawValue.trimmingCharacters(in: .whitespaces)
                            : "RECURRENCE-ID:" + icsUTC(date)
                    }
                case "RRULE", "EXRULE", "RDATE", "EXDATE":
                    recurrence.append(line)
                default:
                    break
                }
            }
        }
        item.start = eventStart
        item.end = eventEnd
        if eventStart != nil { item.isAllDay = eventStartAllDay }
        if item.method?.uppercased() == "COUNTER" {
            item.proposedStart = eventStart
            item.proposedEnd = eventEnd
        }
        if !attendees.isEmpty { item.attendees = attendees }
        if !recurrence.isEmpty { item.recurrence = recurrence }
        let event = eventLines.joined(separator: "\r\n")
        if !eventLines.isEmpty, event.utf8.count <= 64 * 1024 { item.event = event }
        item.detailsVersion = Invite.currentDetailsVersion
        return item.uid != nil && item.method != nil ? item : nil
    }

    private static func icsParty(_ line: ICSContentLine) -> Invite.Party? {
        let value = line.value.trimmingCharacters(in: .whitespaces)
        guard value.lowercased().hasPrefix("mailto:") else { return nil }
        let address = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        guard address.contains("@"), !address.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }) else { return nil }
        let name = line.parameters["CN"].map(unescapeICSText).flatMap { $0.isEmpty ? nil : $0 }
        return Invite.Party(address: address, name: name, status: line.parameters["PARTSTAT"]?.uppercased(),
                               role: line.parameters["ROLE"]?.uppercased())
    }

    private static func icsUTC(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func isAllDayICSDate(_ rawValue: String, params: String) -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var explicitValue: String?
        for param in params.split(separator: ";") {
            let kv = param.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).uppercased() == "VALUE" {
                explicitValue = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")).uppercased()
                break
            }
        }
        if let explicitValue { return explicitValue == "DATE" }
        return trimmed.count == 8
    }

    private static let windowsTimeZoneAliases: [String: String] = [
        "UTC": "UTC",
        "GMT STANDARD TIME": "Europe/London",
        "W. EUROPE STANDARD TIME": "Europe/Berlin",
        "CENTRAL EUROPE STANDARD TIME": "Europe/Budapest",
        "ISRAEL STANDARD TIME": "Asia/Jerusalem",
        "EASTERN STANDARD TIME": "America/New_York",
        "US EASTERN STANDARD TIME": "America/New_York",
        "CENTRAL STANDARD TIME": "America/Chicago",
        "MOUNTAIN STANDARD TIME": "America/Denver",
        "PACIFIC STANDARD TIME": "America/Los_Angeles",
        "ALASKAN STANDARD TIME": "America/Anchorage",
        "HAWAIIAN STANDARD TIME": "Pacific/Honolulu",
        "INDIA STANDARD TIME": "Asia/Kolkata",
        "TOKYO STANDARD TIME": "Asia/Tokyo",
        "AUS EASTERN STANDARD TIME": "Australia/Sydney",
    ]

    private static func icsTimeZone(params: String) -> TimeZone? {
        var tzID: String?
        for param in params.split(separator: ";") {
            let kv = param.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).uppercased() == "TZID" {
                tzID = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
                break
            }
        }
        guard let tzID else { return nil }
        if let direct = TimeZone(identifier: tzID) { return direct }
        if let mapped = windowsTimeZoneAliases[tzID.uppercased()], let resolved = TimeZone(identifier: mapped) {
            return resolved
        }
        return TimeZone(abbreviation: tzID)
    }

    private static func parseICSDate(_ rawValue: String, params: String) -> Date? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tz: TimeZone = trimmed.hasSuffix("Z") ? TimeZone(secondsFromGMT: 0)! : icsTimeZone(params: params) ?? .current

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        if trimmed.hasSuffix("Z") {
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return formatter.date(from: trimmed)
        }
        if trimmed.count == 8 {
            formatter.dateFormat = "yyyyMMdd"
            return formatter.date(from: trimmed)
        }
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.date(from: trimmed)
    }

    private static func unescapeICSText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func calendarFingerprint(_ body: GmailPartBody?, expectedSize: Int?) -> String? {
        guard let body, let encoded = body.data, encoded.utf8.count <= ((256 * 1024 + 2) / 3) * 4 else { return nil }
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let bytes = Data(base64Encoded: base64), bytes.count <= 256 * 1024,
              bytes.count == expectedSize, body.size == bytes.count else { return nil }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func extract(_ payload: GmailPart, limits: MIMELimits = MIMELimits()) -> MIMEExtraction {
        var remaining = max(0, limits.parts), cut: Cut?
        var attachments: [Attachment] = [], invite: Invite?
        var missing: [String] = [], tooLarge = false, malformed = false
        var totalDecoded = 0
        var inlineCalendars: [String: GmailPartBody] = [:]
        func text(_ part: GmailPart, id: String) -> String? {
            guard let encoded = part.body?.data else {
                if part.body?.size == 0 { return "" }
                missing.append(id); return nil
            }
            let budget = max(0, limits.bodyBytes - totalDecoded)
            guard encoded.utf8.count <= ((budget + 2) / 3) * 4 else { tooLarge = true; return nil }
            var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
            guard let bytes = Data(base64Encoded: base64) else { malformed = true; return nil }
            guard bytes.count <= budget else { tooLarge = true; return nil }
            totalDecoded += bytes.count
            let contentType = MessageHeaders(payload: part).value("Content-Type") ?? ""
            let charset = contentType.split(separator: ";").dropFirst().compactMap { parameter -> String? in
                let pieces = parameter.split(separator: "=", maxSplits: 1)
                guard pieces.count == 2, pieces[0].trimmingCharacters(in: .whitespaces).lowercased() == "charset" else { return nil }
                return pieces[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
            }.first
            return MailCharset.text(Array(bytes), charset: charset).replacingOccurrences(of: "\0", with: "")
        }
        func walk(_ part: GmailPart, depth: Int, path: String, bodyAllowed: Bool) -> (Part, MIMEBodySelection) {
            let id = part.partId ?? path
            let mime = String((part.mimeType ?? "application/octet-stream").lowercased().split(separator: ";").first ?? "application/octet-stream")
            let headers = MessageHeaders(payload: part)
            let disposition = (headers.value("Content-Disposition") ?? "").lowercased()
            let attached = !(part.filename ?? "").isEmpty || disposition.hasPrefix("attachment")
            let inline = disposition.hasPrefix("inline")
            let contentID = headers.value("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
            var result = Part(partID: id, mimeType: String(mime.prefix(127)), filename: part.filename.map { String($0.prefix(1024)) },
                size: part.body?.size, attachmentID: part.body?.attachmentId, contentID: contentID.map { String($0.prefix(255)) }, isInline: inline)
            guard depth <= max(0, limits.depth) else { cut = cut ?? .depth; return (result, MIMEBodySelection()) }
            guard remaining > 0 else { cut = cut ?? .parts; return (result, MIMEBodySelection()) }
            remaining -= 1
            if attached || mime == "text/calendar" || (!mime.hasPrefix("multipart/") && mime != "text/plain" && mime != "text/html") {
                attachments.append(Attachment(partID: id, name: MailFileName.safe(part.filename ?? "attachment"),
                    mimeType: result.mimeType, size: result.size, attachmentID: result.attachmentID,
                    contentID: result.contentID, isInline: inline, isInvite: mime == "text/calendar"))
                if attachments[attachments.count - 1].isCalendarFile, inlineCalendars.count < 4,
                   let body = part.body, body.data != nil { inlineCalendars[id] = body }
            }
            if invite?.uid == nil, let body = inlineCalendars[id],
               let encoded = body.data, encoded.utf8.count <= ((256 * 1024 + 2) / 3) * 4 {
                var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
                if let bytes = Data(base64Encoded: base64), let parsed = calendarInvitation(bytes, partID: id) {
                    invite = parsed
                }
            }
            if invite == nil, mime == "text/calendar" { invite = Invite(partID: id) }
            let canSelect = bodyAllowed && !attached
            var selection = MIMEBodySelection()
            if canSelect && mime == "text/plain" { selection.plain = text(part, id: id); selection.plainID = id }
            if canSelect && mime == "text/html" {
                selection.html = text(part, id: id).map(MailCharset.recoverUTF8HTML)
                selection.htmlID = id
            }
            let children = part.parts ?? []
            var relatedRoot = 0
            if canSelect && mime == "multipart/related", let type = headers.value("Content-Type") {
                let start = type.split(separator: ";").dropFirst().compactMap { field -> String? in
                    let pair = field.split(separator: "=", maxSplits: 1)
                    guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "start" else { return nil }
                    return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"<>"))
                }.first
                if let start {
                    relatedRoot = -1
                    if let index = children.firstIndex(where: {
                    MessageHeaders(payload: $0).value("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n")) == start
                }) { relatedRoot = index }
                    else { malformed = true }
                }
            }
            var selectedChildren: [MIMEBodySelection] = []
            for (index, child) in children.enumerated() {
                if cut != nil { break }
                if remaining == 0 { cut = cut ?? .parts; break }
                let selectable = canSelect && mime.hasPrefix("multipart/") && (mime != "multipart/related" || index == relatedRoot)
                let (tree, body) = walk(child, depth: depth + 1, path: path + "." + String(index), bodyAllowed: selectable)
                result.children.append(tree)
                selectedChildren.append(body)
            }
            if !selectedChildren.isEmpty {
                selection = MIMEBodySelection.combine(selectedChildren, alternative: mime == "multipart/alternative")
            }
            return (result, selection)
        }
        let (root, chosen) = walk(payload, depth: 0, path: "0", bodyAllowed: true)
        let body = cut != nil || tooLarge ? MIMEBodySelection() : chosen
        if (2...4).contains(attachments.filter(\.isCalendarFile).count) {
            for index in attachments.indices where attachments[index].isCalendarFile {
                attachments[index].contentSHA256 = calendarFingerprint(inlineCalendars[attachments[index].partID], expectedSize: attachments[index].size)
            }
        }

        var structure = MIMEStructure(root: root, attachments: attachments,
            htmlPartID: body.htmlID, plainPartID: body.plainID, invite: invite, cut: cut)
        structure.markBodyImages(html: body.html)
        return MIMEExtraction(structure: structure, html: body.html, plain: body.plain,
            missingBodyPartIDs: missing, bodyTooLarge: tooLarge, malformedBody: malformed)
    }
}

struct ICSContentLine {
    let name: String
    let parameterText: String
    let parameters: [String: String]
    let value: String

    init?(_ line: String) {
        var quoted = false
        var nameEnd: String.Index?
        var colon: String.Index?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == "\"" {
                quoted.toggle()
            } else if !quoted, character == ";", nameEnd == nil {
                nameEnd = index
            } else if !quoted, character == ":" {
                colon = index
                break
            }
            index = line.index(after: index)
        }
        guard let colon else { return nil }
        name = line[..<(nameEnd ?? colon)].uppercased()
        parameterText = nameEnd.map { String(line[line.index(after: $0)..<colon]) } ?? ""
        value = String(line[line.index(after: colon)...])
        var parameters: [String: String] = [:]
        var field = "", inQuotes = false
        for character in parameterText + ";" {
            if character == "\"" { inQuotes.toggle(); field.append(character); continue }
            guard character == ";", !inQuotes else { field.append(character); continue }
            let pair = field.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                let key = pair[0].trimmingCharacters(in: .whitespaces).uppercased()
                let raw = pair[1].trimmingCharacters(in: .whitespaces)
                let unquoted = raw.count >= 2 && raw.hasPrefix("\"") && raw.hasSuffix("\"") ? String(raw.dropFirst().dropLast()) : raw
                if parameters[key] == nil { parameters[key] = unquoted }
            }
            field = ""
        }
        self.parameters = parameters
    }
}

private struct MIMEBodySelection {
    var html: String?, plain: String?, htmlID: String?, plainID: String?

    static func combine(_ children: [Self], alternative: Bool) -> Self {
        if alternative {
            let html = children.last { $0.html != nil }
            let plain = children.last { $0.plain != nil }
            return Self(html: html?.html, plain: plain?.plain, htmlID: html?.htmlID, plainID: plain?.plainID)
        }
        let plainParts = children.compactMap(\.plain)
        let hasHTML = children.contains { $0.html != nil }
        let htmlParts: [String] = hasHTML ? children.compactMap { child -> String? in
            if let html = child.html { return html }
            guard let plain = child.plain else { return nil }
            let escaped = plain.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "<pre>" + escaped + "</pre>"
        } : []
        return Self(html: hasHTML ? htmlParts.joined(separator: "\n") : nil,
                    plain: plainParts.isEmpty ? nil : plainParts.joined(separator: "\n\n"),
                    htmlID: children.compactMap(\.htmlID).first, plainID: children.compactMap(\.plainID).first)
    }
}

#endif
