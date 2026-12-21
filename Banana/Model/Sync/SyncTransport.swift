import Foundation

struct SyncRequest: Encodable, Sendable, Equatable {
    struct Change: Encodable, Sendable, Equatable {
        var type: String
        var id: String
        var set: [String: JSONValue]
        var clocks: [String: String]
        var delete: String?
        var schema: Int = 1

        private enum CodingKeys: String, CodingKey { case type, id, set, clocks, delete, schema }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(set, forKey: .set)
            try container.encode(clocks, forKey: .clocks)
            if let delete { try container.encode(delete, forKey: .delete) } else { try container.encodeNil(forKey: .delete) }
            try container.encode(schema, forKey: .schema)
        }
    }

    var space: String?
    var device: String
    var since: Int64
    var changes: [Change]

    func body() throws -> Data { CanonicalJSON.data(try CanonicalJSON.value(of: self)) }
}

struct SyncAnswer: Decodable, Sendable, Equatable {
    struct Applied: Codable, Sendable, Equatable {
        var type: String
        var id: String
        var clocks: [String: String]
        var deleted: String?
    }

    struct Record: Codable, Sendable, Equatable {
        var type: String
        var id: String
        var fields: [String: JSONValue]
        var clocks: [String: String]
        var deleted: String?
        var seq: Int64
    }

    struct Rejected: Codable, Sendable, Equatable {
        var type: String
        var id: String
        var reason: String
    }

    struct Consents: Codable, Sendable, Equatable {
        var health: Bool?
    }

    var now: Int64
    var epoch: String?
    var head: Int64?
    var next: Int64?
    var more: Bool
    var applied: [Applied]
    var changes: [Record]
    var rejected: [Rejected]
    var consents: Consents?

    init(now: Int64, epoch: String? = nil, head: Int64? = nil, next: Int64?, more: Bool, applied: [Applied] = [],
         changes: [Record] = [], rejected: [Rejected] = [], consents: Consents? = nil) {
        self.now = now
        self.epoch = epoch
        self.head = head
        self.next = next
        self.more = more
        self.applied = applied
        self.changes = changes
        self.rejected = rejected
        self.consents = consents
    }

    private enum CodingKeys: String, CodingKey { case now, epoch, head, next, more, applied, changes, rejected, consents }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        now = try c.decode(Int64.self, forKey: .now)
        epoch = try c.decodeIfPresent(String.self, forKey: .epoch)
        head = try c.decodeIfPresent(Int64.self, forKey: .head)
        next = try c.decodeIfPresent(Int64.self, forKey: .next)
        more = try c.decodeIfPresent(Bool.self, forKey: .more) ?? false
        applied = try c.decodeIfPresent([Applied].self, forKey: .applied) ?? []
        changes = try c.decodeIfPresent([Record].self, forKey: .changes) ?? []
        rejected = try c.decodeIfPresent([Rejected].self, forKey: .rejected) ?? []
        consents = try c.decodeIfPresent(Consents.self, forKey: .consents)
    }
}

protocol SyncTransport: Sendable {
    func sync(_ request: SyncRequest) async throws -> SyncAnswer
    func putBlob(sha256: String, file: URL, type: String) async throws
    func getBlob(sha256: String) async throws -> URL
    func hasBlob(sha256: String) async throws -> Bool
    func reportSyncState(device: String, seededAt: Date?, flippedAt: Date?, seeded: [String]?) async throws
}

enum SyncTransportError: Error, Equatable {
    case noSession
    case status(Int, String?)
    case malformed

    var isConsent: Bool { self == .status(403, "consent") }

    var isTooLarge: Bool { if case .status(413, _) = self { true } else { false } }

    var isPermanent: Bool {
        guard case .status(let code, _) = self else { return false }
        return (400..<500).contains(code) && ![401, 403, 408, 409, 425, 429].contains(code)
    }
}

struct HTTPSyncTransport: SyncTransport {
    let host: String
    let account: String
    let credentials: @Sendable () async -> (session: String?, account: String?)
    var sessionRefused: @Sendable (_ session: String, _ answer: Data) async -> Void = { _, _ in }
    var urlSession: URLSession = .shared
    var timeout: TimeInterval = 60

    private func request(_ call: BananaService.Call) async throws -> (URLRequest, session: String) {
        let current = await credentials()
        guard let session = current.session, current.account == account else { throw SyncTransportError.noSession }
        var request = BananaService.request(call, host: host, session: session)
        request.timeoutInterval = timeout
        return (request, session)
    }

    private func check(_ response: URLResponse, _ data: Data?, ok: Set<Int>, session: String) async throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard ok.contains(status) else {
            if status == 401 { await sessionRefused(session, data ?? Data()) }
            throw SyncTransportError.status(status, data.flatMap(BananaService.failure(in:)))
        }
    }

    func sync(_ body: SyncRequest) async throws -> SyncAnswer {
        let (prepared, session) = try await request(.sync(try body.body()))
        var request = prepared
        request.setValue("1", forHTTPHeaderField: "X-Banana-Storage-Retry")
        let (data, response) = try await urlSession.data(for: request)
        try await check(response, data, ok: [200], session: session)
        do { return try JSONDecoder().decode(SyncAnswer.self, from: data) }
        catch { throw SyncTransportError.malformed }
    }

    func putBlob(sha256: String, file: URL, type: String) async throws {
        let (prepared, session) = try await request(.blob(method: "PUT", sha256: sha256))
        var request = prepared
        request.setValue(type, forHTTPHeaderField: "X-Banana-Type")
        let size = (try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value ?? 0
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await urlSession.upload(for: request, fromFile: file)
        try await check(response, data, ok: [200, 201, 204], session: session)
    }

    func getBlob(sha256: String) async throws -> URL {
        let (request, session) = try await request(.blob(method: "GET", sha256: sha256))
        let (downloaded, response) = try await urlSession.download(for: request)
        try await check(response, nil, ok: [200], session: session)
        let kept = FileManager.default.temporaryDirectory.appending(path: "blob-\(sha256)-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: downloaded, to: kept)
        return kept
    }

    func hasBlob(sha256: String) async throws -> Bool {
        let (request, session) = try await request(.blob(method: "HEAD", sha256: sha256))
        let (data, response) = try await urlSession.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 204: return true
        case 404: return false
        case 401:
            await sessionRefused(session, data)
            throw SyncTransportError.status(401, nil)
        case let status: throw SyncTransportError.status(status, nil)
        }
    }

    func reportSyncState(device: String, seededAt: Date?, flippedAt: Date?, seeded: [String]?) async throws {
        let (request, session) = try await request(.syncState(device: device, seededAt: seededAt, flippedAt: flippedAt, seeded: seeded))
        let (data, response) = try await urlSession.data(for: request)
        try await check(response, data, ok: [200, 204], session: session)
    }
}
