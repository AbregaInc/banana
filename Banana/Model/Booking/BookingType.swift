import Foundation

struct BookingType: Codable, Equatable, Sendable {
    var title: String
    var slug: String
    var minutes: Int
    var hours: [[BookingSpan]]
    var timeZone: String
    var followsTravel: Bool = true
    var step: Int?
    var bufferBefore: Int
    var bufferAfter: Int
    var notice: Int
    var horizonDays: Int
    var perDay: Int?
    var locations: [BookingPlace]
    var calendar: BookingCalendar?
    var active: Bool
    var order: Int

    static func standard(zone: String) -> BookingType {
        BookingType(title: "Meeting", slug: "meeting", minutes: 30, hours: weekdays9to5, timeZone: zone,
                    step: nil, bufferBefore: 0, bufferAfter: 0, notice: 240, horizonDays: 30, perDay: nil,
                    locations: [BookingPlace(kind: .meet)], calendar: nil, active: true, order: 0)
    }

    static let weekdays9to5: [[BookingSpan]] = (0..<7).map { $0 == 0 || $0 == 6 ? [] : [BookingSpan(start: 540, end: 1020)] }

    static let lengths = [15, 30, 45, 60]

    static func deviceZone(_ zone: TimeZone = .current) -> String {
        let id = zone.identifier
        return id.contains("/") || id == "UTC" ? id : "UTC"
    }

    init(title: String, slug: String, minutes: Int, hours: [[BookingSpan]], timeZone: String, step: Int?,
         bufferBefore: Int, bufferAfter: Int, notice: Int, horizonDays: Int, perDay: Int?,
         locations: [BookingPlace], calendar: BookingCalendar?, active: Bool, order: Int) {
        self.title = title
        self.slug = slug
        self.minutes = minutes
        self.hours = hours
        self.timeZone = timeZone
        self.step = step
        self.bufferBefore = bufferBefore
        self.bufferAfter = bufferAfter
        self.notice = notice
        self.horizonDays = horizonDays
        self.perDay = perDay
        self.locations = locations
        self.calendar = calendar
        self.active = active
        self.order = order
    }

    private enum CodingKeys: String, CodingKey {
        case title, slug, minutes, hours, timeZone, followsTravel, step, bufferBefore, bufferAfter, notice, horizonDays, perDay
        case locations, calendar, active, order
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BookingType.standard(zone: "UTC")
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        title = value(.title, d.title)
        slug = value(.slug, d.slug)
        minutes = value(.minutes, d.minutes)
        let hours: [[BookingSpan]] = value(.hours, d.hours)
        self.hours = hours.count == 7 ? hours : d.hours
        timeZone = value(.timeZone, d.timeZone)
        followsTravel = value(.followsTravel, true)
        step = try? c.decodeIfPresent(Int.self, forKey: .step)
        bufferBefore = value(.bufferBefore, 0)
        bufferAfter = value(.bufferAfter, 0)
        notice = value(.notice, d.notice)
        horizonDays = value(.horizonDays, d.horizonDays)
        perDay = try? c.decodeIfPresent(Int.self, forKey: .perDay)
        let places: [LossyPlace] = value(.locations, [])
        let known = places.compactMap(\.place)
        locations = known.isEmpty ? d.locations : known
        calendar = try? c.decodeIfPresent(BookingCalendar.self, forKey: .calendar)
        active = value(.active, true)
        order = value(.order, 0)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(slug, forKey: .slug)
        try c.encode(minutes, forKey: .minutes)
        try c.encode(hours, forKey: .hours)
        try c.encode(timeZone, forKey: .timeZone)
        try c.encode(followsTravel, forKey: .followsTravel)
        try c.encodeIfPresent(step, forKey: .step)
        try c.encode(bufferBefore, forKey: .bufferBefore)
        try c.encode(bufferAfter, forKey: .bufferAfter)
        try c.encode(notice, forKey: .notice)
        try c.encode(horizonDays, forKey: .horizonDays)
        try c.encodeIfPresent(perDay, forKey: .perDay)
        try c.encode(locations, forKey: .locations)
        try c.encodeIfPresent(calendar, forKey: .calendar)
        try c.encode(active, forKey: .active)
        try c.encode(order, forKey: .order)
    }

    private struct LossyPlace: Decodable {
        let place: BookingPlace?
        init(from decoder: Decoder) throws { place = try? BookingPlace(from: decoder) }
    }

    var openDays: [Int] { (0..<7).filter { !hours[$0].isEmpty } }

    func place(_ kind: BookingPlace.Kind) -> BookingPlace? {
        locations.first { $0.kind == kind || ($0.kind.isPhone && kind.isPhone) }
    }

    mutating func set(_ kind: BookingPlace.Kind, to place: BookingPlace?) {
        let index = locations.firstIndex { $0.kind == kind || ($0.kind.isPhone && kind.isPhone) }
        switch (index, place) {
        case let (index?, place?): locations[index] = place
        case let (index?, nil): locations.remove(at: index)
        case let (nil, place?): locations.append(place)
        case (nil, nil): break
        }
    }

    var usablePlaces: [BookingPlace] { locations.filter(\.isUsable) }

    var hasValidTitle: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var hasValidMeetingLinks: Bool { locations.allSatisfy(\.hasValidLink) }

    var canSave: Bool { hasValidTitle && hasValidMeetingLinks }
}

struct BookingSpan: Codable, Hashable, Sendable {
    var start: Int
    var end: Int

    init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        start = try c.decode(Int.self)
        end = try c.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(start)
        try c.encode(end)
    }

    static func hoursNotice(_ spans: [BookingSpan], meetingMinutes: Int) -> String? {
        let ordered = spans.sorted { $0.start < $1.start }
        if zip(ordered, ordered.dropFirst()).contains(where: { $0.0.end > $0.1.start }) {
            return "These hours overlap."
        }
        if spans.contains(where: { $0.end - $0.start < meetingMinutes }) {
            return "A time range is shorter than the meeting."
        }
        return nil
    }

    var isValid: Bool { start >= 0 && end <= 1440 && start < end }
}

struct BookingPlace: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case meet, zoom
        case phoneHostCalls = "phone_host_calls"
        case phoneGuestCalls = "phone_guest_calls"
        case inPerson = "in_person"
        case link

        var isPhone: Bool { self == .phoneHostCalls || self == .phoneGuestCalls }

        var placeID: String {
            switch self {
            case .meet: "meet"
            case .zoom: "zoom"
            case .phoneHostCalls, .phoneGuestCalls: "phone"
            case .inPerson: "in_person"
            case .link: "link"
            }
        }
    }

    var id: String
    var kind: Kind
    var url: String?
    var phone: String?
    var address: String?

    init(kind: Kind, url: String? = nil, phone: String? = nil, address: String? = nil) {
        id = kind.placeID
        self.kind = kind
        self.url = url
        self.phone = phone
        self.address = address
    }

    private enum CodingKeys: String, CodingKey { case id, kind, url, phone, address }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? kind.placeID
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        phone = try? c.decodeIfPresent(String.self, forKey: .phone)
        address = try? c.decodeIfPresent(String.self, forKey: .address)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        switch kind {
        case .zoom, .link: try c.encodeIfPresent(url, forKey: .url)
        case .phoneGuestCalls: try c.encodeIfPresent(phone, forKey: .phone)
        case .inPerson: try c.encodeIfPresent(address, forKey: .address)
        case .meet, .phoneHostCalls: break
        }
    }

    var hasValidLink: Bool {
        switch kind {
        case .zoom, .link: BookingPlace.httpsURL(url) != nil
        case .meet, .phoneHostCalls, .phoneGuestCalls, .inPerson: true
        }
    }

    var isUsable: Bool {
        switch kind {
        case .meet, .phoneHostCalls: return true
        case .zoom, .link: return BookingPlace.httpsURL(url) != nil
        case .phoneGuestCalls: return !(phone ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        case .inPerson: return !(address ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    static func httpsURL(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), text.count <= 500,
              let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    static func isZoom(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "zoom.us" || host.hasSuffix(".zoom.us")
    }
}

struct BookingCalendar: Codable, Equatable, Sendable {
    var email: String?
    var id: String
}

enum BookingSlug {
    static func make(from title: String, taken: Set<String>) -> String {
        let plain = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var slug = ""
        var dash = false
        for scalar in plain.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if dash, !slug.isEmpty { slug.append("-") }
                slug.unicodeScalars.append(scalar)
                dash = false
            } else {
                dash = true
            }
        }
        slug = String(slug.prefix(36)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "meeting" }
        guard taken.contains(slug) else { return slug }
        var n = 2
        while taken.contains("\(slug)-\(n)") { n += 1 }
        return "\(slug)-\(n)"
    }
}
