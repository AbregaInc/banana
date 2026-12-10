#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import CryptoKit
import Foundation

enum DesktopCloudRelay {
    static let maximumFrame = 4 * 1024 * 1024 + 64

    static func nonce() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    static func valid(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func identifier(of frame: Data) throws -> String {
        guard (60...maximumFrame).contains(frame.count),
              let id = String(data: frame.prefix(32), encoding: .ascii), valid(id) else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        return id
    }

    static func seal<Value: Encodable>(_ value: Value, id: String, challenge: String,
                                       pairing: DesktopPeerLink.Pairing, response: Bool) throws -> Data {
        guard valid(id), valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let encoded = try JSONEncoder().encode(value)
        let sealed = try ChaChaPoly.seal(encoded, using: key(pairing), authenticating: context(id, challenge, response))
        let frame = Data(id.utf8) + sealed.combined
        guard frame.count <= maximumFrame else { throw DesktopPeerLink.Failure.invalidMessage }
        return frame
    }

    static func open<Value: Decodable>(_ type: Value.Type, frame: Data, id: String, challenge: String,
                                        pairing: DesktopPeerLink.Pairing, response: Bool) throws -> Value {
        guard try identifier(of: frame) == id, valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let sealed = try ChaChaPoly.SealedBox(combined: frame.dropFirst(32))
        return try JSONDecoder().decode(type, from: ChaChaPoly.open(sealed, using: key(pairing),
                                       authenticating: context(id, challenge, response)))
    }

    private static func key(_ pairing: DesktopPeerLink.Pairing) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pairing.key),
                              info: Data("banana-desktop-relay-v1".utf8), outputByteCount: 32)
    }

    private static func context(_ id: String, _ challenge: String, _ response: Bool) -> Data {
        Data((challenge + id + (response ? "response" : "request")).utf8)
    }

    private static func chunkContext(_ id: String, _ challenge: String) -> Data {
        Data((challenge + id + "chunk").utf8)
    }

    static func sealChunk(_ value: DesktopPeerLink.Response, id: String, challenge: String,
                          pairing: DesktopPeerLink.Pairing) throws -> Data {
        guard valid(id), valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let encoded = try JSONEncoder().encode(value)
        let sealed = try ChaChaPoly.seal(encoded, using: key(pairing), authenticating: chunkContext(id, challenge))
        var frame = Data([0x2b])
        frame.append(contentsOf: id.utf8)
        frame.append(sealed.combined)
        guard frame.count <= maximumFrame else { throw DesktopPeerLink.Failure.invalidMessage }
        return frame
    }

    static func openChunk(frame: Data, id: String, challenge: String,
                          pairing: DesktopPeerLink.Pairing) throws -> DesktopPeerLink.Response {
        guard (61...maximumFrame).contains(frame.count),
              frame.first == 0x2b,
              let frameID = String(data: frame.subdata(in: 1..<33), encoding: .ascii),
              frameID == id, valid(challenge) else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        let sealed = try ChaChaPoly.SealedBox(combined: frame.dropFirst(33))
        return try JSONDecoder().decode(
            DesktopPeerLink.Response.self,
            from: ChaChaPoly.open(sealed, using: key(pairing), authenticating: chunkContext(id, challenge))
        )
    }

    private final class ActivityClock: @unchecked Sendable {
        private let lock = NSLock()
        private var last = ContinuousClock.now
        func touch() { lock.withLock { last = .now } }
        func deadline(after timeout: Duration) -> ContinuousClock.Instant { lock.withLock { last + timeout } }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    final class Socket: @unchecked Sendable {
        let task: URLSessionWebSocketTask
        private let session: URLSession

        init(_ request: URLRequest) {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
            task = session.webSocketTask(with: request)
            task.maximumMessageSize = maximumFrame
            task.resume()
        }

        func close() {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
    }

    static func exchange(_ request: DesktopPeerLink.Request, over url: URLRequest, pairing: DesktopPeerLink.Pairing,
                         timeout: Duration) async throws -> DesktopPeerLink.Response {
        try await exchangeStream(request, over: url, pairing: pairing, timeout: timeout) { _ in }
    }

    static func exchangeStream(_ request: DesktopPeerLink.Request, over url: URLRequest, pairing: DesktopPeerLink.Pairing,
                               timeout: Duration,
                               onChunk: @escaping @Sendable (DesktopPeerLink.Response) async -> Void) async throws -> DesktopPeerLink.Response {
        let socket = Socket(url)
        defer { socket.close() }
        let clock = ActivityClock()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: DesktopPeerLink.Response.self) { group in
                group.addTask {
                    guard case .string(let challenge) = try await socket.task.receive(), valid(challenge) else {
                        throw DesktopPeerLink.Failure.invalidMessage
                    }
                    clock.touch()
                    let id = nonce()
                    try await socket.task.send(.data(try seal(request, id: id, challenge: challenge, pairing: pairing, response: false)))
                    while true {
                        guard case .data(let frame) = try await socket.task.receive() else {
                            throw DesktopPeerLink.Failure.invalidMessage
                        }
                        clock.touch()
                        if frame.first == 0x2b {
                            let chunk = try openChunk(frame: frame, id: id, challenge: challenge, pairing: pairing)
                            await onChunk(chunk)
                            continue
                        }
                        return try open(DesktopPeerLink.Response.self, frame: frame, id: id, challenge: challenge,
                                        pairing: pairing, response: true)
                    }
                }
                group.addTask {
                    while true {
                        let deadline = clock.deadline(after: timeout)
                        let now = ContinuousClock.now
                        if now >= deadline { break }
                        let step = min(now.duration(to: deadline), .seconds(5))
                        try await Task.sleep(for: max(step, .milliseconds(50)))
                    }
                    socket.close()
                    throw DesktopPeerLink.Failure.timeout
                }
                defer { group.cancelAll(); socket.close() }
                guard let result = try await group.next() else { throw DesktopPeerLink.Failure.unavailable }
                return result
            }
        } onCancel: {
            socket.close()
        }
    }

    static func sealRequestV2(
        _ request: DesktopPeerLink.Request,
        id: String,
        challenge: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> (frame: Data, session: DesktopPeerCrypto.Session) {
        guard valid(id), valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let (payload, session) = try DesktopPeerCrypto.sealRequest(
            request,
            requestID: id,
            challenge: challenge,
            clientPrivateKey: clientPrivateKey,
            hostPublicKey: hostPublicKey
        )
        let frame = Data(id.utf8) + payload
        guard frame.count <= maximumFrame else { throw DesktopPeerLink.Failure.invalidMessage }
        return (frame, session)
    }

    static func openRequestV2(
        frame: Data,
        id: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        authorize: (Data) -> DesktopPeerCrypto.PeerAuthorization
    ) throws -> DesktopPeerCrypto.OpenedRequest<DesktopPeerLink.Request> {
        guard try identifier(of: frame) == id, valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        return try DesktopPeerCrypto.openRequest(
            DesktopPeerLink.Request.self,
            payload: Data(frame.dropFirst(32)),
            requestID: id,
            challenge: challenge,
            hostPrivateKey: hostPrivateKey,
            authorize: authorize
        )
    }

    static func sealResponseV2(
        _ response: DesktopPeerLink.Response,
        id: String,
        session: DesktopPeerCrypto.Session
    ) throws -> Data {
        guard valid(id) else { throw DesktopPeerLink.Failure.invalidMessage }
        let payload = try DesktopPeerCrypto.sealResponse(response, session: session)
        let frame = Data(id.utf8) + payload
        guard frame.count <= maximumFrame else { throw DesktopPeerLink.Failure.invalidMessage }
        return frame
    }

    static func openResponseV2(
        frame: Data,
        id: String,
        session: DesktopPeerCrypto.Session
    ) throws -> DesktopPeerLink.Response {
        guard try identifier(of: frame) == id else { throw DesktopPeerLink.Failure.invalidMessage }
        return try DesktopPeerCrypto.openResponse(
            DesktopPeerLink.Response.self,
            payload: Data(frame.dropFirst(32)),
            session: session
        )
    }

    static func sealChunkV2(
        _ chunk: DesktopPeerLink.Response,
        id: String,
        sequence: UInt32,
        session: DesktopPeerCrypto.Session
    ) throws -> Data {
        guard valid(id) else { throw DesktopPeerLink.Failure.invalidMessage }
        let payload = try DesktopPeerCrypto.sealChunk(chunk, sequence: sequence, session: session)
        var frame = Data([DesktopPeerCrypto.chunkPrefixByte])
        frame.append(contentsOf: id.utf8)
        frame.append(payload)
        guard frame.count <= maximumFrame else { throw DesktopPeerLink.Failure.invalidMessage }
        return frame
    }

    static func openChunkV2(
        frame: Data,
        id: String,
        expectedSequence: UInt32,
        session: DesktopPeerCrypto.Session
    ) throws -> DesktopPeerLink.Response {
        guard (61...maximumFrame).contains(frame.count),
              frame.first == DesktopPeerCrypto.chunkPrefixByte,
              let frameID = String(data: frame.subdata(in: 1..<33), encoding: .ascii),
              frameID == id else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        return try DesktopPeerCrypto.openChunk(
            DesktopPeerLink.Response.self,
            payload: Data(frame.dropFirst(33)),
            expectedSequence: expectedSequence,
            session: session
        )
    }

    static func exchangeStreamV2(
        _ request: DesktopPeerLink.Request,
        over url: URLRequest,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey,
        timeout: Duration,
        onChunk: @escaping @Sendable (DesktopPeerLink.Response) async -> Void
    ) async throws -> DesktopPeerLink.Response {
        let socket = Socket(url)
        defer { socket.close() }
        let clock = ActivityClock()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: DesktopPeerLink.Response.self) { group in
                group.addTask {
                    guard case .string(let challenge) = try await socket.task.receive(), valid(challenge) else {
                        throw DesktopPeerLink.Failure.invalidMessage
                    }
                    clock.touch()
                    let id = nonce()
                    let (requestFrame, session) = try sealRequestV2(
                        request,
                        id: id,
                        challenge: challenge,
                        clientPrivateKey: clientPrivateKey,
                        hostPublicKey: hostPublicKey
                    )
                    try await socket.task.send(.data(requestFrame))
                    var expectedSequence: UInt32 = 0
                    while true {
                        guard case .data(let frame) = try await socket.task.receive() else {
                            throw DesktopPeerLink.Failure.invalidMessage
                        }
                        clock.touch()
                        if frame.first == DesktopPeerCrypto.chunkPrefixByte {
                            let chunk = try openChunkV2(
                                frame: frame,
                                id: id,
                                expectedSequence: expectedSequence,
                                session: session
                            )
                            expectedSequence &+= 1
                            await onChunk(chunk)
                            continue
                        }
                        return try openResponseV2(frame: frame, id: id, session: session)
                    }
                }
                group.addTask {
                    while true {
                        let deadline = clock.deadline(after: timeout)
                        let now = ContinuousClock.now
                        if now >= deadline { break }
                        let step = min(now.duration(to: deadline), .seconds(5))
                        try await Task.sleep(for: max(step, .milliseconds(50)))
                    }
                    socket.close()
                    throw DesktopPeerLink.Failure.timeout
                }
                defer { group.cancelAll(); socket.close() }
                guard let result = try await group.next() else { throw DesktopPeerLink.Failure.unavailable }
                return result
            }
        } onCancel: {
            socket.close()
        }
    }
}
#endif
