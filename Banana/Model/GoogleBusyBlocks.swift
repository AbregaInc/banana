import Foundation

enum GoogleBusyBlocks {
    static let itemIDKey = "bananaItemID"
    static let variantKey = "bananaVariant"

    static let sourceKeyName = "bananaSource"
    static let writerKey = "bananaWriter"
    static let inputsKey = "bananaInputs"

    static func inputsHash(_ parts: [String]) -> String {
        "v1-" + String(fnv1a(parts.joined(separator: "\u{1F}")), radix: 16)
    }

    static func sourceKey(calendarID: String, eventID: String) -> String {
        "src-" + String(fnv1a([calendarID, eventID].joined(separator: "\u{1F}")), radix: 16)
    }

    static func sources(of properties: GoogleEvent.ExtendedProperties?) -> Set<String> {
        let raw = properties?.shared?[sourceKeyName] ?? properties?.private?[sourceKeyName] ?? ""
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("src-") })
    }

    private static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 { hash ^= UInt64(byte); hash &*= 1_099_511_628_211 }
        return hash
    }

    static func mirrorID(title: String, start: Date, end: Date) -> String {
        let fingerprint = [title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
                           String(start.timeIntervalSinceReferenceDate.bitPattern),
                           String(end.timeIntervalSinceReferenceDate.bitPattern)].joined(separator: "\u{1F}")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in fingerprint.utf8 { hash ^= UInt64(byte); hash &*= 1_099_511_628_211 }
        return "mirror-\(String(hash, radix: 16))"
    }

    static func body(title: String,
                     start: Date,
                     end: Date,
                     timeZoneID: String,
                     appItemID: String,
                     variant: String,
                     isAllDay: Bool = false,
                     sources: [String] = [],
                     writer: String? = nil,
                     inputs: String? = nil) -> [String: Any] {
        var privateProperties = [itemIDKey: appItemID, variantKey: variant]
        if !sources.isEmpty { privateProperties[sourceKeyName] = sources.joined(separator: ",") }
        if let writer { privateProperties[writerKey] = writer }
        if let inputs { privateProperties[inputsKey] = inputs }
        var properties: [String: Any] = ["private": privateProperties]
        if !sources.isEmpty { properties["shared"] = [sourceKeyName: sources.joined(separator: ",")] }
        return [
            "summary": title,
            "start": isAllDay
                ? ["date": GoogleCalendarDates.dateString(start), "dateTime": NSNull()] as [String: Any]
                : ["dateTime": rfc3339(start), "timeZone": timeZoneID] as [String: Any],
            "end": isAllDay
                ? ["date": GoogleCalendarDates.dateString(end), "dateTime": NSNull()] as [String: Any]
                : ["dateTime": rfc3339(end), "timeZone": timeZoneID] as [String: Any],
            "transparency": "opaque",
            "visibility": isPlaceholderTitle(title) ? "default" : "private",
            "reminders": ["useDefault": false, "overrides": []],
            "extendedProperties": properties,
        ]
    }

    private static func isPlaceholderTitle(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Busy") == .orderedSame
    }

    static func content(title: String, start: Date, end: Date, isAllDay: Bool) -> String {
        let span = isAllDay
            ? [GoogleCalendarDates.dateString(start), GoogleCalendarDates.dateString(end)]
            : [String(wholeSecond(start)), String(wholeSecond(end))]
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([title, isAllDay ? "day" : "time"] + span).joined(separator: "\u{1F}")
    }

    static func wholeSecond(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970))
    }

    static func ownershipFilter(variant: String) -> String {
        "\(variantKey)=\(variant)"
    }

    static func itemFilter(appItemID: String) -> String {
        "\(itemIDKey)=\(appItemID)"
    }

    static func appItemID(fromPrivateProperties properties: [String: String]?,
                          variant: String) -> String? {
        guard let properties,
              properties[variantKey] == variant,
              let id = properties[itemIDKey],
              !id.isEmpty
        else { return nil }
        return id
    }

    private static func rfc3339(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(wholeSecond(date))))
    }
}
