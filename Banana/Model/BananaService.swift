import Combine
import CryptoKit
import Foundation

enum BananaService {
    static let host: String? = configured("BananaServiceHost")
    static let googleServerClientID: String? = configured("BananaGoogleServerClient").map(fullClientID)

    static func fullClientID(_ value: String) -> String {
        let ending = ".apps.googleusercontent.com"
        return value.hasSuffix(ending) ? value : value + ending
    }

    static var isAvailable: Bool {
        #if PI_DEVELOPMENT
        false
        #else
        host != nil && googleServerClientID != nil
        #endif
    }

    static func configured(_ key: String, in bundle: Bundle = .main) -> String? {
        guard let value = (bundle.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }

    static let registrationLasts: TimeInterval = 24 * 60 * 60

    static func registrationDue(_ device: Device, session: String,
                                last: (device: Device, session: String, at: Date)?, now: Date) -> Bool {
        guard let last, last.device == device, last.session == session else { return true }
        return now.timeIntervalSince(last.at) >= registrationLasts
    }

    enum Registration: Equatable, Sendable {
        case registered
        case failed
        case taken
    }

    static func registration(status: Int, failure: String?) -> Registration {
        if status == 204 { return .registered }
        return status == 409 && failure == "device_taken" ? .taken : .failed
    }

    @MainActor
    final class DeviceRegistrar {
        private(set) var last: (device: Device, session: String, at: Date)?
        private var inFlight: (id: UUID, task: Task<Void, Never>)?
        private var generation: UInt64 = 0

        func reset() {
            generation &+= 1
            last = nil
        }

        func registerIfDue(
            current: @escaping @MainActor () -> (session: String, device: Device)?,
            now: @escaping @MainActor () -> Date = Date.init,
            send: @escaping @MainActor (Device) async -> Registration,
            renew: @escaping @MainActor () -> Void,
            onRegistered: @escaping @MainActor (Device) -> Void
        ) async {
            while let running = inFlight {
                await running.task.value
            }
            guard let (session, device) = current() else { return }
            guard BananaService.registrationDue(device, session: session, last: last, now: now()) else { return }
            let id = UUID()
            let startGeneration = generation
            let task = Task { @MainActor [weak self] in
                defer {
                    if self?.inFlight?.id == id { self?.inFlight = nil }
                }
                var sent = device
                var outcome = await send(sent)
                if outcome == .taken {
                    renew()
                    guard let fresh = current(), fresh.session == session else { return }
                    sent = fresh.device
                    outcome = await send(sent)
                }
                guard outcome == .registered else { return }
                guard let self, self.generation == startGeneration, current()?.session == session else { return }
                self.last = (sent, session, now())
                onRegistered(sent)
            }
            inFlight = (id, task)
            await task.value
        }
    }

    struct Device: Codable, Equatable, Sendable {
        var id: String
        var platform: String
        var push: String?
        var pushEnv: String
        var bundle: String
        var providerProtocol: Int? = nil
        var capabilities: [String]? = nil
        var secret: String? = nil
    }

    static func deviceCapabilities(modules: ModuleChoice, mailAlerts: Bool = true) -> [String] {
        #if BANANA_PUBLIC
        return []
        #else
        guard modules.includes(.email) else { return [] }
        return mailAlerts ? ["mail", "mailAlerts"] : ["mail"]
        #endif
    }

    struct Account: Codable, Equatable {
        struct Google: Codable, Equatable, Hashable {
            var email: String
            var status: String
            var watching: Int
            var access: Bool?
            var capabilities: GoogleAccountCapabilities? = nil
            var permissionScopes: [String: [String]]? = nil
        }
        var id: String
        var google: [Google]
        var devices: Int
        var seeded: [String]? = nil
        var hasIPhone: Bool? = nil
        var icloud: String? = nil
        var flipped: Bool? = nil
        var featureAccess: FeatureAccessPolicy? = nil

        private enum CodingKeys: String, CodingKey { case id, google, devices, seeded, icloud, flipped, featureAccess }

        init(id: String, google: [Google], devices: Int, seeded: [String]? = nil, hasIPhone: Bool? = nil,
             icloud: String? = nil, flipped: Bool? = nil, featureAccess: FeatureAccessPolicy? = nil) {
            self.id = id
            self.google = google
            self.devices = devices
            self.seeded = seeded
            self.hasIPhone = hasIPhone ?? seeded.map { _ in true }
            self.icloud = icloud
            self.flipped = flipped
            self.featureAccess = featureAccess
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            google = try c.decode([Google].self, forKey: .google)
            devices = try c.decode(Int.self, forKey: .devices)
            seeded = try c.decodeIfPresent([String].self, forKey: .seeded)
            hasIPhone = c.contains(.seeded) ? seeded != nil : nil
            icloud = try c.decodeIfPresent(String.self, forKey: .icloud)
            flipped = try c.decodeIfPresent(Bool.self, forKey: .flipped)
            featureAccess = try c.decodeIfPresent(FeatureAccessPolicy.self, forKey: .featureAccess)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(google, forKey: .google)
            try c.encode(devices, forKey: .devices)
            if let hasIPhone { if hasIPhone { try c.encode(seeded ?? [], forKey: .seeded) } else { try c.encodeNil(forKey: .seeded) } }
            try c.encodeIfPresent(icloud, forKey: .icloud)
            try c.encodeIfPresent(flipped, forKey: .flipped)
            try c.encodeIfPresent(featureAccess, forKey: .featureAccess)
        }
    }

    struct SignInAnswer: Decodable {
        var session: String?
        var account: Account
    }

    struct Channel: Codable, Equatable, Sendable {
        var id: String
        var email: String
        var calendarId: String
        var resourceId: String?
        var status: String
        var expiresAt: Double?
    }

    struct ChannelsAnswer: Decodable { var channels: [Channel] }

    struct OpenedChannel: Decodable, Equatable, Sendable {
        var id: String
        var token: String
        var address: String
        var ttlSeconds: Int
    }

    enum Call {
        case signIn(code: String, device: Device)
        case identity(idToken: String, device: Device)
        case account
        case linkKey
        case calendarSnapshot(from: Int64, to: Int64)
        case calendarRead(CloudCalendarRequest)
        case calendarOperation(Data)
        case mailRead(Data)
        case mailDraft(Data)
        case mailAttachment(email: String, operation: String, hash: String, data: Data)
        case mailOperation(Data)
        case mailFeed(Data)
        case mailCheck(Data)
        case mailContent(Data)
        case mailSenderPolicy(Data)
        case mailSenders(Data)
        case mailSenderImage(id: String)
        case serverCalendars(email: String, ids: [String])
        case deleteAccount(code: String)
        case endSession(everywhere: Bool)
        case device(Device)
        case channels
        case openChannel(email: String, calendarID: String)
        case confirmChannel(id: String, resourceID: String, expiration: Date)
        case closeChannel(id: String)
        case unlink(email: String)
        case alertSettings(leads: [Int], timeZone: String)
        case heldAlerts(device: String, report: HeldReport)
        case clearAlert(id: String, device: String)
        case clearMailAlert(account: String, thread: String?, message: String?, device: String)
        case usage(Data)
        case diagnostics(Data)
        case performance(Data)
        case problemReport(Data)
        case sync(Data)
        case blob(method: String, sha256: String)
        case syncState(device: String, seededAt: Date?, flippedAt: Date?, seeded: [String]?)
        case healthConsent(granted: Bool, version: String, device: String)
        case booking
        case claimHandle(handle: String, timeZone: String?)
        case upcomingBookings

        var onlyReads: Bool {
            switch self {
            case .account, .linkKey, .calendarSnapshot, .calendarRead, .mailRead, .mailFeed, .mailContent,
                 .channels, .booking, .upcomingBookings:
                true
            default:
                false
            }
        }
    }

    static func repeats(_ call: Call, after error: Error, attempt: Int) -> Bool {
        attempt == 0 && call.onlyReads && (error as? URLError)?.code == .networkConnectionLost
    }

    struct BookingState: Codable, Equatable, Sendable {
        struct TypeLink: Codable, Equatable, Sendable {
            var slug: String
            var title: String
            var active: Bool
            var link: URL
        }
        var handle: String?
        var link: URL?
        var suggested: [String]
        var name: String?
        var timeZone: String?
        var types: [TypeLink]

        init(handle: String? = nil, link: URL? = nil, suggested: [String] = [], name: String? = nil,
             timeZone: String? = nil, types: [TypeLink] = []) {
            self.handle = handle
            self.link = link
            self.suggested = suggested
            self.name = name
            self.timeZone = timeZone
            self.types = types
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            handle = try c.decodeIfPresent(String.self, forKey: .handle)
            link = try c.decodeIfPresent(URL.self, forKey: .link)
            suggested = try c.decodeIfPresent([String].self, forKey: .suggested) ?? []
            name = try c.decodeIfPresent(String.self, forKey: .name)
            timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
            types = try c.decodeIfPresent([TypeLink].self, forKey: .types) ?? []
        }

        var site: String? {
            guard let link, var parts = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return nil }
            parts.path = ""
            parts.query = nil
            return parts.string
        }
    }

    struct ClaimedHandle: Codable, Equatable, Sendable {
        var handle: String
        var link: URL
    }

    static func handleRefusal(status: Int, data: Data) -> BookingHandle.Problem? {
        switch (status, failure(in: data)) {
        case (409, _): return .taken
        case (400, "reserved"): return .reserved
        case (400, "zone"): return nil
        case (400, _): return .invalid
        default: return nil
        }
    }

    static func zoneRefused(status: Int, data: Data) -> Bool {
        status == 400 && failure(in: data) == "zone"
    }

    struct UpcomingBookings: Codable, Equatable, Sendable {
        struct Booking: Codable, Equatable, Sendable, Identifiable {
            struct Guest: Codable, Equatable, Sendable {
                var name: String?
                var email: String?
                var phone: String?
            }
            struct Place: Codable, Equatable, Sendable {
                var kind: String
                var detail: String?
            }
            var id: String
            var title: String
            var start: Date
            var end: Date
            var status: String
            var invited: Bool
            var guest: Guest
            var place: Place?
            var createdAt: Date? = nil
        }
        var bookings: [Booking]

        static func decode(_ data: Data) throws -> UpcomingBookings {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let text = try decoder.singleValueContainer().decode(String.self)
                let withFraction = ISO8601DateFormatter()
                withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO date: \(text)"))
            }
            return try decoder.decode(UpcomingBookings.self, from: data)
        }
    }

    static func request(_ call: Call, host: String, session: String?) -> URLRequest {
        let (method, path, body): (String, String, Data?) = {
            let encode = { (value: [String: Any]) in try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
            switch call {
            case .signIn(let code, let device):
                return ("POST", "/v1/google", encode(["code": code, "device": deviceJSON(device)]))
            case .identity(let idToken, let device):
                return ("POST", "/v1/google/identity", encode(["idToken": idToken, "device": deviceJSON(device)]))
            case .account:
                return ("GET", "/v1/account", nil)
            case .linkKey:
                return ("GET", "/v1/account/link-key", nil)
            case .serverCalendars(let email, let ids):
                return ("PUT", "/v1/google/calendars", encode(["email": email, "ids": ids]))
            case .mailRead(let body): return ("POST", "/v1/mail/read", body)
            case .mailDraft(let body): return ("POST", "/v1/mail/draft", body)
            case .mailAttachment(_, let operation, let hash, let data): return ("PUT", "/v1/mail/attachment/\(operation)/\(hash)", data)
            case .mailOperation(let body): return ("POST", "/v1/mail/operation", body)
            case .mailFeed(let body): return ("POST", "/v1/mail/feed", body)
            case .mailCheck(let body): return ("POST", "/v1/mail/check", body)
            case .mailContent(let body): return ("POST", "/v1/mail/content", body)
            case .mailSenderPolicy(let body): return ("POST", "/v1/mail/sender-policy", body)
            case .mailSenders(let body): return ("POST", "/v1/mail/senders", body)
            case .mailSenderImage(let id): return ("GET", "/v1/mail/sender-image/\(id)", nil)
            case .calendarOperation(let body):
                return ("POST", "/v1/calendar/operation", body)
            case .calendarRead(let read):
                return ("POST", "/v1/calendar/read", try? JSONEncoder().encode(read))
            case .calendarSnapshot(let from, let to):
                return ("GET", "/v1/calendar/snapshot?from=\(from)&to=\(to)", nil)
            case .channels:
                return ("GET", "/v1/google/channels", nil)
            case .openChannel(let email, let calendarID):
                return ("POST", "/v1/google/channels", encode(["email": email.lowercased(), "calendarId": calendarID]))
            case .confirmChannel(let id, let resourceID, let expiration):
                return ("PUT", "/v1/google/channels/\(id)", encode(["resourceId": resourceID,
                                                                    "expiration": Int64(expiration.timeIntervalSince1970 * 1000)]))
            case .closeChannel(let id):
                return ("DELETE", "/v1/google/channels/\(id)", nil)
            case .deleteAccount(let code):
                return ("DELETE", "/v1/account", encode(["code": code]))
            case .endSession(let everywhere):
                return ("DELETE", "/v1/session", everywhere ? encode(["everywhere": true]) : nil)
            case .device(let device):
                var json = deviceJSON(device)
                json["id"] = nil
                return ("PUT", "/v1/devices/\(device.id)", encode(json))
            case .unlink(let email):
                return ("DELETE", "/v1/google", encode(["email": email.lowercased()]))
            case .alertSettings(let leads, let timeZone):
                return ("PUT", "/v1/account/alerts", encode(["leads": leads, "timeZone": timeZone]))
            case .heldAlerts(let device, let report):
                var body: [String: Any] = ["device": device, "ids": report.ids, "quiet": report.quiet]
                if let calendars = report.calendars { body["calendars"] = calendars }
                return ("PUT", "/v1/alerts/held", encode(body))
            case .clearAlert(let id, let device):
                return ("POST", "/v1/alerts/clear", encode(["id": id, "device": device]))
            case .clearMailAlert(let account, let thread, let message, let device):
                var body: [String: Any] = ["account": account.lowercased(), "device": device]
                if let thread, !thread.isEmpty { body["thread"] = thread }
                if let message, !message.isEmpty { body["message"] = message }
                return ("POST", "/v1/mail/alerts/clear", encode(body))
            case .usage(let batch):
                return ("POST", "/v1/usage", batch)
            case .performance(let batch):
                return ("POST", "/v1/performance", batch)
            case .diagnostics(let batch):
                return ("POST", "/v1/diagnostics", batch)
            case .problemReport(let body):
                return ("POST", "/v1/reports", body)
            case .sync(let body):
                return ("POST", "/v2/sync", body)
            case .blob(let method, let sha256):
                return (method, "/v2/blobs/\(sha256)", nil)
            case .syncState(let device, let seededAt, let flippedAt, let seeded):
                var body: [String: Any] = [:]
                if let seededAt { body["seededAt"] = Int64(seededAt.timeIntervalSince1970 * 1000) }
                if let flippedAt { body["flippedAt"] = Int64(flippedAt.timeIntervalSince1970 * 1000) }
                if let seeded { body["seeded"] = Array(Set(seeded)).sorted() }
                return ("PUT", "/v2/devices/\(device)/sync-state", encode(body))
            case .healthConsent(let granted, let version, let device):
                return granted ? ("PUT", "/v2/consents/health", encode(["version": version, "device": device]))
                               : ("DELETE", "/v2/consents/health", nil)
            case .booking:
                return ("GET", "/v1/booking", nil)
            case .claimHandle(let handle, let timeZone):
                var body: [String: Any] = ["handle": handle]
                if let timeZone { body["timeZone"] = timeZone }
                return ("PUT", "/v1/booking", encode(body))
            case .upcomingBookings:
                return ("GET", "/v1/booking/upcoming", nil)
            }
        }()
        var request = URLRequest(url: URL(string: "\(base(host))\(path)")!)
        request.httpMethod = method
        switch call {
        case .signIn, .identity, .account:
            request.setValue("cloud", forHTTPHeaderField: "X-Banana-Calendar-Transport")
        default:
            break
        }
        request.timeoutInterval = 20
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if case .mailAttachment(let email, _, _, _) = call {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(email, forHTTPHeaderField: "X-Banana-Mail-Account")
        }
        if let session { request.setValue("Bearer \(session)", forHTTPHeaderField: "Authorization") }
        return request
    }

    static func base(_ host: String) -> String {
        #if DEBUG
        host.hasPrefix("http://") ? host : "https://\(host)"
        #else
        "https://\(host)"
        #endif
    }

    static func desktopRelayRequest(host: String, session: String, link: String, hostChallenge: String?) -> URLRequest? {
        guard var url = URLComponents(string: base(host)) else { return nil }
        url.scheme = url.scheme == "http" ? "ws" : "wss"
        url.path = "/v1/desktop/" + link + (hostChallenge == nil ? "/client" : "/host")
        url.queryItems = hostChallenge.map { [URLQueryItem(name: "nonce", value: $0)] }
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + session, forHTTPHeaderField: "Authorization")
        return request
    }

    @MainActor
    static func signOut(session: String, host: String, everywhere: Bool, transport: URLSession = .shared,
                        clearLocal: () -> Void) async -> Int? {
        clearLocal()
        let ending = request(.endSession(everywhere: everywhere), host: host, session: session)
        guard let (_, response) = try? await transport.data(for: ending) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    private static func deviceJSON(_ device: Device) -> [String: Any] {
        var json: [String: Any] = ["id": device.id, "platform": device.platform, "pushEnv": device.pushEnv,
                                   "bundle": device.bundle]
        json["push"] = device.push ?? NSNull()
        if let providerProtocol = device.providerProtocol { json["providerProtocol"] = providerProtocol }
        if let capabilities = device.capabilities { json["capabilities"] = capabilities }
        if let secret = device.secret { json["secret"] = secret }
        return json
    }

    static func reproves(in data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reprove"] as? Bool) == true
    }

    static func wasDeleted(in data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["deleted"] as? Bool) == true
    }

    enum AfterRefusal: Equatable { case use(String), signOut }
    static func afterRefusal(refused: String, stored: String?) -> AfterRefusal {
        if let stored, !stored.isEmpty, stored != refused { return .use(stored) }
        return .signOut
    }

    static let legacySessionKeychainAccount = "banana-session"

    private static func normalizedHost(_ host: String?) -> String {
        (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func sessionKeychainAccount(for host: String?) -> String {
        let normalized = normalizedHost(host)
        return normalized.isEmpty ? legacySessionKeychainAccount : "\(legacySessionKeychainAccount):\(normalized)"
    }

    static func sessionRefusalKey(host: String?, session: String) -> String {
        let payload = "\(normalizedHost(host))\n\(session)"
        return SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    struct StoredSessionResolution: Equatable, Sendable {
        enum Source: Equatable, Sendable { case scopedSynced, scopedLocal, legacy }
        var session: String
        var source: Source
        var needsKeychainRepair: Bool
    }

    static func resolveStoredSession(
        host: String?,
        scopedSynced: String?,
        scopedLocal: String?,
        legacySynced: String?,
        legacyLocal: String?,
        refusedKey: String?
    ) -> StoredSessionResolution? {
        func usable(_ candidate: String?) -> String? {
            guard let candidate, !candidate.isEmpty else { return nil }
            if let refusedKey, !refusedKey.isEmpty,
               sessionRefusalKey(host: host, session: candidate) == refusedKey {
                return nil
            }
            return candidate
        }
        if let synced = usable(scopedSynced) {
            return StoredSessionResolution(
                session: synced,
                source: .scopedSynced,
                needsKeychainRepair: scopedLocal != synced
            )
        }
        if let local = usable(scopedLocal) {
            return StoredSessionResolution(
                session: local,
                source: .scopedLocal,
                needsKeychainRepair: scopedSynced != local
            )
        }
        if let legacy = usable(legacySynced) ?? usable(legacyLocal) {
            return StoredSessionResolution(
                session: legacy,
                source: .legacy,
                needsKeychainRepair: true
            )
        }
        return nil
    }

    static func failure(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    }

    static func operationForLog(_ call: Call) -> String? {
        let body: Data
        switch call {
        case .calendarOperation(let data), .mailOperation(let data): body = data
        default: return nil
        }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let operation = json["operationID"] as? String else { return nil }
        var parts = [json["action"] as? String ?? "operation", "op", String(operation.lowercased().prefix(8))]
        if let event = json["eventID"] as? String ?? (json["body"] as? [String: Any])?["id"] as? String {
            parts += ["event", CalendarWriteJournal.shortEvent(event)]
        }
        return parts.joined(separator: " ")
    }

    static func failureForLog(in data: Data) -> String? {
        if let code = failure(in: data) { return code }
        let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
        return (error?["message"] as? String).map { String($0.prefix(120)) }
    }

    static func isSyncPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["b"] as? [String: Any])?["k"] as? String == "sync"
    }

    static func isBookingPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["b"] as? [AnyHashable: Any])?["k"] as? String == "booking"
    }

    struct BookingPushTarget: Equatable, Sendable {
        var calendarID: String?
        var eventID: String?
        var start: Date?
        var cancelled = false
        var taskID: String? = nil
    }

    static func bookingTarget(_ userInfo: [AnyHashable: Any]) -> BookingPushTarget? {
        guard let b = userInfo["b"] as? [AnyHashable: Any], b["k"] as? String == "booking" else { return nil }
        let text = { (key: String) in (b[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        var start: Date?
        if let ms = b["start"] as? NSNumber, !(b["start"] is Bool) {
            start = Date(timeIntervalSince1970: ms.doubleValue / 1000)
        } else if let iso = text("start") {
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            start = withFraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        }
        let cancelled = b["cancelled"] as? Bool == true || text("status") == "cancelled" || text("kind") == "cancelled"
        return BookingPushTarget(calendarID: text("cal"), eventID: text("event"), start: start, cancelled: cancelled)
    }

    static func isCalendarPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["b"] as? [String: Any])?["k"] as? String == "calendar"
    }

    static func isMailPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["b"] as? [AnyHashable: Any])?["k"] as? String == "mail"
    }

    struct MailPushTarget: Equatable, Sendable {
        var account: String
        var thread: String?
        var message: String?

        func clears(_ alert: MailPushTarget) -> Bool {
            guard account == alert.account else { return false }
            if let message { return alert.message == message }
            if let thread { return alert.thread == thread }
            return alert.thread == nil && alert.message == nil
        }
    }

    static func isMailAlertPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["b"] as? [AnyHashable: Any])?["k"] as? String == "mail-alert"
    }

    static func mailAlertTarget(_ userInfo: [AnyHashable: Any]) -> MailPushTarget? {
        mailTarget(in: userInfo, kind: "mail-alert")
    }

    static func mailClearTarget(_ userInfo: [AnyHashable: Any]) -> MailPushTarget? {
        mailTarget(in: userInfo, kind: "mail-clear")
    }

    private static func mailTarget(in userInfo: [AnyHashable: Any], kind: String) -> MailPushTarget? {
        guard let b = userInfo["b"] as? [AnyHashable: Any], b["k"] as? String == kind,
              let rawAccount = (b["a"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawAccount.isEmpty else { return nil }
        let thread = (b["t"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let message = (b["m"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return MailPushTarget(account: rawAccount, thread: thread, message: message)
    }

    static func alertID(planItemID: String) -> String {
        guard let hash = planItemID.lastIndex(of: "#") else { return planItemID }
        let infoID = String(planItemID[..<hash]), lead = String(planItemID[planItemID.index(after: hash)...])
        guard let route = GoogleCalendarIDs.rawEventRoute(from: infoID) else { return planItemID }
        return "\(route.calendarID)|\(route.eventID)|\(lead)"
    }

    static func alertRoute(of id: String) -> (calendarID: String, eventID: String)? {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    static func alertClearID(_ userInfo: [AnyHashable: Any]) -> String? {
        guard let b = userInfo["b"] as? [AnyHashable: Any], b["k"] as? String == "alert-clear" else { return nil }
        return b["id"] as? String
    }

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    static func calendarWatchChanges(
        calendars: some Publisher<[GoogleCalendar], Never>,
        accounts: some Publisher<[GoogleAccountCredential], Never>,
        unreadable: some Publisher<Set<String>, Never>,
        excluded: some Publisher<Set<String>, Never>
    ) -> some Publisher<Void, Never> {
        Publishers.CombineLatest4(calendars.removeDuplicates(), accounts.removeDuplicates(),
                                  unreadable.removeDuplicates(), excluded.removeDuplicates())
            .dropFirst()
            .map { _ in () }
    }

    static func watchPlan(wanted: [String: [String]], channels: [Channel], now: Date,
                          renewWithin: TimeInterval = 24 * 60 * 60)
        -> (open: [(email: String, calendarID: String)], close: [Channel], replaced: [String: [Channel]]) {
        let cutoff = (now.timeIntervalSince1970 + renewWithin) * 1000
        let key = { (email: String, id: String) in "\(email.lowercased())\n\(id)" }
        let wantedKeys = Set(wanted.flatMap { email, ids in ids.map { key(email, $0) } })
        let live = channels.filter { $0.status == "live" && $0.resourceId != nil }
        let byKey = Dictionary(grouping: live, by: { key($0.email, $0.calendarId) })
        var open: [(String, String)] = [], close: [Channel] = [], replaced: [String: [Channel]] = [:]
        for (email, ids) in wanted.sorted(by: { $0.key < $1.key }) {
            for id in ids {
                let k = key(email, id)
                let mine = (byKey[k] ?? []).sorted { ($0.expiresAt ?? 0) > ($1.expiresAt ?? 0) }
                if let best = mine.first, (best.expiresAt ?? 0) > cutoff {
                    close += mine.dropFirst()
                } else {
                    open.append((email.lowercased(), id))
                    if !mine.isEmpty { replaced[k] = mine }
                }
            }
        }
        close += live.filter { !wantedKeys.contains(key($0.email, $0.calendarId)) }
        return (open.map { (email: $0.0, calendarID: $0.1) }, close, replaced)
    }

    static func accountsToLink(connected: [String], linked: Set<String>, signedIn: Bool) -> [String] {
        let linked = Set(linked.map { $0.lowercased() })
        return connected.map { $0.lowercased() }.filter { !signedIn || !linked.contains($0) }
    }

    static func accountsToSignInAgain(connected: [String], account: Account?) -> Set<String> {
        guard let account else { return [] }
        let without = Set(account.google.filter { $0.access == false }.map { $0.email.lowercased() })
        return Set(connected.map { $0.lowercased() }).intersection(without)
    }

    static func updatesAreInstant(pushRegistered: Bool, account: Account?) -> Bool {
        pushRegistered && (account?.google.contains { $0.status == "ok" && $0.watching > 0 } ?? false)
    }

    static func watchLists(calendars: [(account: String, id: String, hidden: Bool)], excluded: Set<String>) -> [String: [String]] {
        var lists: [String: [String]] = [:]
        for calendar in calendars where !calendar.hidden
            && !excluded.contains(calendar.id) && !excluded.contains(GoogleCalendarIDs.calendarInfoID(calendar.id)) {
            lists[calendar.account.lowercased(), default: []].append(calendar.id)
        }
        return lists.mapValues { Array(Set($0)).sorted() }
    }

    static func alertCalendars(read: [String]?, lastRead: [String]?, excluded: Set<String>) -> [String]? {
        read ?? lastRead?.filter { !excluded.contains($0) && !excluded.contains(GoogleCalendarIDs.calendarInfoID($0)) }
    }

    struct HeldReport: Equatable {
        var ids: [String]
        var calendars: [String]?
        var quiet: [String]

        init(ids: [String], calendars: [String]?, quiet: [String]) {
            self.ids = Array(Set(ids)).sorted()
            self.calendars = calendars.map { Array(Set($0)).sorted() }
            self.quiet = Array(Set(quiet)).sorted().prefix(500).map { $0 }
        }
    }

    static let watchSyncConcurrency = 5

    enum WatchOpenOutcome: Equatable, Sendable {
        case opened(resourceID: String, expiration: Date)
        case unsupported
        case failed(String)
    }

    struct WatchSyncSummary: Equatable, Sendable {
        var opened: Int
        var failed: Int
        var newlyUnwatchable: [String]
        var failedDescriptions: [String]
    }

    @MainActor
    private final class IndexedResults<Output> {
        var values: [Output?]

        init(count: Int) {
            values = Array(repeating: nil, count: count)
        }
    }

    @MainActor
    static func mapBounded<Input, Output>(
        _ items: [Input],
        maxConcurrency: Int = watchSyncConcurrency,
        transform: @escaping @MainActor (Input) async -> Output
    ) async -> [Output] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, items.count))
        let results = IndexedResults<Output>(count: items.count)
        var nextIndex = 0
        await withTaskGroup(of: Void.self) { group in
            while nextIndex < limit {
                let index = nextIndex
                let item = items[index]
                nextIndex += 1
                group.addTask { @MainActor in
                    results.values[index] = await transform(item)
                }
            }
            while await group.next() != nil {
                if nextIndex < items.count {
                    let index = nextIndex
                    let item = items[index]
                    nextIndex += 1
                    group.addTask { @MainActor in
                        results.values[index] = await transform(item)
                    }
                }
            }
        }
        return results.values.compactMap { $0 }
    }

    @MainActor
    static func forEachBounded<Input>(
        _ items: [Input],
        maxConcurrency: Int = watchSyncConcurrency,
        operation: @escaping @MainActor (Input) async -> Void
    ) async {
        _ = await mapBounded(items, maxConcurrency: maxConcurrency, transform: operation)
    }

    @MainActor
    static func closeChannel(
        _ channel: Channel,
        closeWatch: @escaping @MainActor (String, String, String) async -> Void,
        deleteChannel: @escaping @MainActor (String) async -> Void
    ) async {
        if let resource = channel.resourceId {
            async let google: Void = closeWatch(channel.id, resource, channel.email)
            async let service: Void = deleteChannel(channel.id)
            _ = await (google, service)
        } else {
            await deleteChannel(channel.id)
        }
    }

    @MainActor
    static func closeChannels(
        _ channels: [Channel],
        maxConcurrency: Int = watchSyncConcurrency,
        closeWatch: @escaping @MainActor (String, String, String) async -> Void,
        deleteChannel: @escaping @MainActor (String) async -> Void
    ) async {
        await forEachBounded(channels, maxConcurrency: maxConcurrency) { channel in
            await closeChannel(channel, closeWatch: closeWatch, deleteChannel: deleteChannel)
        }
    }

    @MainActor
    static func syncServerCalendars(
        _ wanted: [String: [String]],
        maxConcurrency: Int = watchSyncConcurrency,
        send: @escaping @MainActor (String, [String]) async -> Void
    ) async {
        let accounts = wanted.sorted { $0.key < $1.key }
        await forEachBounded(accounts, maxConcurrency: maxConcurrency) { email, ids in
            await send(email, ids)
        }
    }

    @MainActor
    static func anyAccountRequiresCloudCalendar(
        _ emails: [String],
        maxConcurrency: Int = watchSyncConcurrency,
        check: @escaping @MainActor (String) async -> Bool?
    ) async -> Bool {
        let results = await mapBounded(emails.sorted(), maxConcurrency: maxConcurrency, transform: check)
        return results.contains { $0 != false }
    }

    private enum OpenItemOutcome: Sendable {
        case skipped
        case opened
        case unwatchable(String)
        case failed(String?)
    }

    @MainActor
    static func executeWatchPlan(
        open: [(email: String, calendarID: String)],
        close: [Channel],
        replaced: [String: [Channel]],
        maxConcurrency: Int = watchSyncConcurrency,
        openChannel: @escaping @MainActor (String, String) async -> OpenedChannel?,
        openWatch: @escaping @MainActor (String, String, OpenedChannel) async -> WatchOpenOutcome,
        confirmChannel: @escaping @MainActor (String, String, Date) async -> Bool,
        closeWatch: @escaping @MainActor (String, String, String) async -> Void,
        deleteChannel: @escaping @MainActor (String) async -> Void
    ) async -> WatchSyncSummary {
        await closeChannels(close, maxConcurrency: maxConcurrency, closeWatch: closeWatch, deleteChannel: deleteChannel)
        let activeWorkers = max(1, min(open.count, max(1, maxConcurrency)))
        let replacedConcurrency = max(1, max(1, maxConcurrency) / activeWorkers)
        let outcomes = await mapBounded(open, maxConcurrency: maxConcurrency) { item -> OpenItemOutcome in
            guard let channel = await openChannel(item.email, item.calendarID) else { return .skipped }
            switch await openWatch(item.calendarID, item.email, channel) {
            case .opened(let resourceID, let expiration):
                guard await confirmChannel(channel.id, resourceID, expiration) else { return .failed(nil) }
                let oldChannels = replaced["\(item.email)\n\(item.calendarID)"] ?? []
                await closeChannels(oldChannels, maxConcurrency: replacedConcurrency,
                                    closeWatch: closeWatch, deleteChannel: deleteChannel)
                return .opened
            case .unsupported:
                await deleteChannel(channel.id)
                return .unwatchable(item.calendarID)
            case .failed(let message):
                await deleteChannel(channel.id)
                return .failed(message)
            }
        }
        var opened = 0
        var failed = 0
        var newlyUnwatchable: [String] = []
        var failedDescriptions: [String] = []
        for outcome in outcomes {
            switch outcome {
            case .skipped:
                break
            case .opened:
                opened += 1
            case .unwatchable(let calendarID):
                newlyUnwatchable.append(calendarID)
            case .failed(let message):
                failed += 1
                if let message { failedDescriptions.append(message) }
            }
        }
        return WatchSyncSummary(
            opened: opened,
            failed: failed,
            newlyUnwatchable: newlyUnwatchable,
            failedDescriptions: failedDescriptions
        )
    }

    @MainActor
    static func finishSignedInPass(
        registerDevice: @escaping @MainActor () async -> Void,
        sendWatchLists: @escaping @MainActor () async -> Void,
        refreshBookings: @escaping @MainActor () async -> Void
    ) async {
        await registerDevice()
        async let watches: Void = sendWatchLists()
        async let bookings: Void = refreshBookings()
        _ = await (watches, bookings)
    }

    @MainActor
    static func completeGoogleSignIn(
        setWorking: @escaping @MainActor (Bool) -> Void,
        signIn: @escaping @MainActor () async -> Bool,
        startWatchSync: @escaping @MainActor () -> Void
    ) async {
        setWorking(true)
        defer { setWorking(false) }
        guard await signIn() else { return }
        startWatchSync()
    }

    static func alertEvent(infoID: String) -> String? {
        GoogleCalendarIDs.rawEventRoute(from: infoID).map { "\($0.calendarID)|\($0.eventID)" }
    }
}
