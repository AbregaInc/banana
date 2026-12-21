#if DEBUG
import Foundation

final class CalendarRigServer: @unchecked Sendable {
    struct Request: Codable {
        let at: Double
        let kind: String
        let calendar: String
    }

    static let personal = "owner@plan.example"
    static let work = "work@group.calendar.google.com"
    static let side = "side@group.calendar.google.com"
    static let shared = CalendarRigServer()

    private struct State: Codable {
        var revision = 1
        var events: [String: [String: Data]] = [:]
    }

    private let lock = NSLock()
    private var state = State()
    private var log: [Request] = []
    private var stateURL: URL?
    var latency: TimeInterval = 0.4
    var onRequest: (@Sendable (String) -> Void)?

    func open(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        stateURL = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        } else {
            seed()
            save()
        }
    }

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return log }

    func liveEvents(_ calendar: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return decoded(calendar).filter { $0["status"] as? String != "cancelled" }
    }

    func move(_ id: String, in calendar: String, to start: Date, minutes: Int) {
        lock.lock(); defer { lock.unlock() }
        guard var event = decoded(calendar).first(where: { $0["id"] as? String == id }) else { return }
        event["start"] = ["dateTime": GoogleCalendarDates.rfc3339(start)]
        event["end"] = ["dateTime": GoogleCalendarDates.rfc3339(start.addingTimeInterval(Double(minutes) * 60))]
        put(event, in: calendar)
        save()
    }

    func add(_ id: String, _ title: String, in calendar: String, at start: Date, minutes: Int, place: String) {
        lock.lock(); defer { lock.unlock() }
        put(["id": id, "iCalUID": id + "@plan.example", "status": "confirmed", "summary": title, "location": place,
             "start": ["dateTime": GoogleCalendarDates.rfc3339(start)],
             "end": ["dateTime": GoogleCalendarDates.rfc3339(start.addingTimeInterval(Double(minutes) * 60))]], in: calendar)
        save()
    }

    func cancel(_ id: String, in calendar: String) {
        lock.lock(); defer { lock.unlock() }
        guard var event = decoded(calendar).first(where: { $0["id"] as? String == id }) else { return }
        event["status"] = "cancelled"
        put(event, in: calendar)
        save()
    }

    private func seed() {
        let today = Calendar.current.startOfDay(for: Date())
        func add(_ id: String, _ title: String, _ calendar: String, day: Int, hour: Double, minutes: Int, place: String? = nil) {
            let start = today.addingTimeInterval((Double(day) * 24 + hour) * 3600)
            var event: [String: Any] = [
                "id": id, "iCalUID": id + "@plan.example", "status": "confirmed", "summary": title,
                "start": ["dateTime": GoogleCalendarDates.rfc3339(start)],
                "end": ["dateTime": GoogleCalendarDates.rfc3339(start.addingTimeInterval(Double(minutes) * 60))]]
            if let place { event["location"] = place }
            put(event, in: calendar)
        }
        for day in -1..<21 {
            add("standup\(day + 1)", "Standup", Self.work, day: day, hour: 9.5, minutes: 30)
            add("review\(day + 1)", "Design review", Self.work, day: day, hour: 11, minutes: 60)
            add("lunch\(day + 1)", "Lunch with Noor", Self.personal, day: day, hour: 13, minutes: 60,
                place: day % 2 == 0 ? "12 Harbour Road" : nil)
            add("focus\(day + 1)", "Writing", Self.side, day: day, hour: 15, minutes: 90)
            if day % 3 == 0 {
                add("evening\(day + 1)", "Pottery class", Self.personal, day: day, hour: 19.5, minutes: 90, place: "48 Mill Lane")
            }
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        put(["id": "fair", "iCalUID": "fair@plan.example", "status": "confirmed", "summary": "Book fair", "transparency": "transparent",
             "start": ["date": format.string(from: today)],
             "end": ["date": format.string(from: today.addingTimeInterval(2.5 * 86_400))]], in: Self.personal)
    }

    private func decoded(_ calendar: String) -> [[String: Any]] {
        (state.events[calendar] ?? [:]).values.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
    }

    @discardableResult
    private func put(_ event: [String: Any], in calendar: String) -> [String: Any] {
        state.revision += 1
        var event = event
        event["revision"] = state.revision
        event["etag"] = "\"\(state.revision)\""
        event["updated"] = GoogleCalendarDates.rfc3339(Date())
        event["creator"] = ["email": Self.personal]
        event["organizer"] = ["email": Self.personal, "self": true]
        let id = event["id"] as? String ?? "made\(state.revision)"
        event["id"] = id
        state.events[calendar, default: [:]][id] = try? JSONSerialization.data(withJSONObject: event)
        return event
    }

    private func save() {
        guard let stateURL, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    func answer(_ request: URLRequest, body: Data?) -> (status: Int, body: [String: Any])? {
        guard let url = request.url, let host = url.host else { return nil }
        if host == "oauth2.googleapis.com" {
            note("token", "")
            return (200, ["access_token": "rig", "expires_in": 3600, "scope": GoogleScopes.calendarList])
        }
        guard host == "www.googleapis.com", url.decodedPathWithoutTrailingSlashes.hasPrefix("/calendar/v3/") else { return nil }
        if url.decodedPathWithoutTrailingSlashes.hasSuffix("/calendarList") {
            note("list", "")
            return (200, ["items": [
                ["id": Self.personal, "summary": "Personal", "backgroundColor": "#7986cb", "accessRole": "owner", "primary": true],
                ["id": Self.work, "summary": "Work", "backgroundColor": "#33b679", "accessRole": "owner", "dataOwner": Self.personal],
                ["id": Self.side, "summary": "Side", "backgroundColor": "#f6bf26", "accessRole": "owner", "dataOwner": Self.personal],
            ]])
        }
        guard let calendar = GoogleRequestRouting.calendarID(fromRequestURL: url) else { return (404, [:]) }
        let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let method = request.httpMethod ?? "GET"
        let isCollection = url.decodedPathWithoutTrailingSlashes.hasSuffix("/events")
        let id = isCollection ? "" : url.lastPathComponent
        if url.decodedPathWithoutTrailingSlashes.hasSuffix("/watch") { return (404, [:]) }
        let payload = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let kind = method != "GET" ? "write" : !isCollection ? "event" : query["privateExtendedProperty"] != nil ? "owned" : "events"
        note(kind, calendar)
        lock.lock(); defer { lock.unlock() }
        switch method {
        case "GET" where isCollection:
            return (200, ["items": listed(calendar, query), "nextSyncToken": String(state.revision)])
        case "GET":
            guard let event = decoded(calendar).first(where: { $0["id"] as? String == id }) else { return (404, [:]) }
            return (200, event)
        case "POST":
            var event = payload
            event["status"] = "confirmed"
            let made = put(event, in: calendar)
            save()
            return (200, made)
        case "PATCH", "PUT", "DELETE":
            guard var event = decoded(calendar).first(where: { $0["id"] as? String == id }),
                  event["status"] as? String != "cancelled" else { return (404, [:]) }
            if let version = request.value(forHTTPHeaderField: "If-Match"), version != event["etag"] as? String { return (412, [:]) }
            if method == "DELETE" { event["status"] = "cancelled" } else { event.merge(payload) { _, new in new } }
            let changed = put(event, in: calendar)
            save()
            return (200, changed)
        default:
            return (404, [:])
        }
    }

    private func listed(_ calendar: String, _ query: [String: String]) -> [[String: Any]] {
        if let token = query["syncToken"].flatMap(Int.init) {
            return decoded(calendar).filter { ($0["revision"] as? Int ?? 0) > token }
        }
        let property = query["privateExtendedProperty"]?.split(separator: "=", maxSplits: 1).map(String.init)
        let from = query["timeMin"].flatMap(GoogleCalendarDates.parseRFC3339) ?? .distantPast
        let to = query["timeMax"].flatMap(GoogleCalendarDates.parseRFC3339) ?? .distantFuture
        return decoded(calendar).filter { event in
            guard event["status"] as? String != "cancelled" else { return false }
            if let property, property.count == 2 {
                let own = (event["extendedProperties"] as? [String: Any])?["private"] as? [String: String]
                guard own?[property[0]] == property[1] else { return false }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: event),
                  let parsed = try? JSONDecoder().decode(GoogleEvent.self, from: data),
                  let span = GoogleCalendarDates.range(of: parsed) else { return false }
            return span.end > from && span.start < to
        }
    }

    private func note(_ kind: String, _ calendar: String) {
        lock.lock()
        log.append(Request(at: Date().timeIntervalSinceReferenceDate, kind: kind, calendar: calendar))
        lock.unlock()
        onRequest?(kind)
    }
}

final class CalendarRigProtocol: URLProtocol, @unchecked Sendable {
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool {
        ["http", "https"].contains(request.url?.scheme ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let server = CalendarRigServer.shared
        guard let answer = server.answer(request, body: body), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        nonisolated(unsafe) let loader = self
        let data = (try? JSONSerialization.data(withJSONObject: answer.body)) ?? Data()
        let thread = Thread.current
        DispatchQueue.global().asyncAfter(deadline: .now() + server.latency) {
            loader.perform(#selector(CalendarRigProtocol.finish(_:)), on: thread,
                           with: CalendarRigAnswer(url: url, status: answer.status, data: data), waitUntilDone: false)
        }
    }

    @objc private func finish(_ answer: CalendarRigAnswer) {
        guard !isStopped, let response = HTTPURLResponse(url: answer.url, statusCode: answer.status, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { isStopped = true }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
}

final class CalendarRigAnswer: NSObject {
    let url: URL
    let status: Int
    let data: Data

    init(url: URL, status: Int, data: Data) {
        self.url = url
        self.status = status
        self.data = data
    }
}
#endif
