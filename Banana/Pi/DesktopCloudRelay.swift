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

    private static func packFrame(id: String, payload: Data, chunk: Bool = false) throws -> Data {
        let headerLength = chunk ? 33 : 32
        guard valid(id), payload.count <= maximumFrame - headerLength else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        var frame = Data()
        frame.reserveCapacity(headerLength + payload.count)
        if chunk {
            frame.append(DesktopPeerCrypto.chunkPrefixByte)
        }
        frame.append(contentsOf: id.utf8)
        frame.append(payload)
        return frame
    }

    private static func unpackFrame(_ frame: Data, id: String, challenge: String? = nil) throws -> Data {
        guard try identifier(of: frame) == id, challenge.map(valid) ?? true else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        return Data(frame.dropFirst(32))
    }

    private static func unpackChunkFrame(_ frame: Data, id: String, challenge: String? = nil) throws -> Data {
        guard (61...maximumFrame).contains(frame.count),
              frame.first == DesktopPeerCrypto.chunkPrefixByte,
              let frameID = String(data: frame.dropFirst(1).prefix(32), encoding: .ascii),
              valid(frameID),
              frameID == id,
              challenge.map(valid) ?? true else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        return Data(frame.dropFirst(33))
    }

    static func seal<Value: Encodable>(_ value: Value, id: String, challenge: String,
                                       pairing: DesktopPeerLink.Pairing, response: Bool) throws -> Data {
        guard valid(id), valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let encoded = try JSONEncoder().encode(value)
        let sealed = try ChaChaPoly.seal(encoded, using: key(pairing), authenticating: context(id, challenge, response))
        return try packFrame(id: id, payload: sealed.combined)
    }

    static func open<Value: Decodable>(_ type: Value.Type, frame: Data, id: String, challenge: String,
                                        pairing: DesktopPeerLink.Pairing, response: Bool) throws -> Value {
        let payload = try unpackFrame(frame, id: id, challenge: challenge)
        let sealed = try ChaChaPoly.SealedBox(combined: payload)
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
        return try packFrame(id: id, payload: sealed.combined, chunk: true)
    }

    static func openChunk(frame: Data, id: String, challenge: String,
                          pairing: DesktopPeerLink.Pairing) throws -> DesktopPeerLink.Response {
        let payload = try unpackChunkFrame(frame, id: id, challenge: challenge)
        let sealed = try ChaChaPoly.SealedBox(combined: payload)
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

    private struct ExchangeCodec<State>: Sendable {
        let sealRequest: @Sendable (_ id: String, _ challenge: String) throws -> (frame: Data, state: State)
        let openChunk: @Sendable (_ frame: Data, _ id: String, _ challenge: String, _ state: inout State) throws -> DesktopPeerLink.Response
        let openResponse: @Sendable (_ frame: Data, _ id: String, _ challenge: String, _ state: State) throws -> DesktopPeerLink.Response
    }

    private struct StreamStateV2: Sendable {
        let session: DesktopPeerCrypto.Session
        var expectedSequence: UInt32 = 0
    }

    private static func runExchangeStream<State>(
        over url: URLRequest,
        timeout: Duration,
        codec: ExchangeCodec<State>,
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
                    let (requestFrame, initialState) = try codec.sealRequest(id, challenge)
                    var state = initialState
                    try await socket.task.send(.data(requestFrame))
                    while true {
                        guard case .data(let frame) = try await socket.task.receive() else {
                            throw DesktopPeerLink.Failure.invalidMessage
                        }
                        clock.touch()
                        if frame.first == DesktopPeerCrypto.chunkPrefixByte {
                            let chunk = try codec.openChunk(frame, id, challenge, &state)
                            await onChunk(chunk)
                            continue
                        }
                        return try codec.openResponse(frame, id, challenge, state)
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

    static func exchange(_ request: DesktopPeerLink.Request, over url: URLRequest, pairing: DesktopPeerLink.Pairing,
                         timeout: Duration) async throws -> DesktopPeerLink.Response {
        try await exchangeStream(request, over: url, pairing: pairing, timeout: timeout) { _ in }
    }

    static func exchangeStream(_ request: DesktopPeerLink.Request, over url: URLRequest, pairing: DesktopPeerLink.Pairing,
                               timeout: Duration,
                               onChunk: @escaping @Sendable (DesktopPeerLink.Response) async -> Void) async throws -> DesktopPeerLink.Response {
        let codec = ExchangeCodec<Void>(
            sealRequest: { id, challenge in
                (try seal(request, id: id, challenge: challenge, pairing: pairing, response: false), ())
            },
            openChunk: { frame, id, challenge, _ in
                try openChunk(frame: frame, id: id, challenge: challenge, pairing: pairing)
            },
            openResponse: { frame, id, challenge, _ in
                try open(DesktopPeerLink.Response.self, frame: frame, id: id, challenge: challenge, pairing: pairing, response: true)
            }
        )
        return try await runExchangeStream(over: url, timeout: timeout, codec: codec, onChunk: onChunk)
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
        return (try packFrame(id: id, payload: payload), session)
    }

    static func openRequestV2(
        frame: Data,
        id: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        authorize: (Data) -> DesktopPeerCrypto.PeerAuthorization
    ) throws -> DesktopPeerCrypto.OpenedRequest<DesktopPeerLink.Request> {
        let payload = try unpackFrame(frame, id: id, challenge: challenge)
        return try DesktopPeerCrypto.openRequest(
            DesktopPeerLink.Request.self,
            payload: payload,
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
        return try packFrame(id: id, payload: payload)
    }

    static func openResponseV2(
        frame: Data,
        id: String,
        session: DesktopPeerCrypto.Session
    ) throws -> DesktopPeerLink.Response {
        let payload = try unpackFrame(frame, id: id)
        return try DesktopPeerCrypto.openResponse(
            DesktopPeerLink.Response.self,
            payload: payload,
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
        return try packFrame(id: id, payload: payload, chunk: true)
    }

    static func openChunkV2(
        frame: Data,
        id: String,
        expectedSequence: UInt32,
        session: DesktopPeerCrypto.Session
    ) throws -> DesktopPeerLink.Response {
        let payload = try unpackChunkFrame(frame, id: id)
        return try DesktopPeerCrypto.openChunk(
            DesktopPeerLink.Response.self,
            payload: payload,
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
        let codec = ExchangeCodec<StreamStateV2>(
            sealRequest: { id, challenge in
                let (frame, session) = try sealRequestV2(
                    request,
                    id: id,
                    challenge: challenge,
                    clientPrivateKey: clientPrivateKey,
                    hostPublicKey: hostPublicKey
                )
                return (frame, StreamStateV2(session: session))
            },
            openChunk: { frame, id, _, state in
                let chunk = try openChunkV2(
                    frame: frame,
                    id: id,
                    expectedSequence: state.expectedSequence,
                    session: state.session
                )
                state.expectedSequence &+= 1
                return chunk
            },
            openResponse: { frame, id, _, state in
                try openResponseV2(frame: frame, id: id, session: state.session)
            }
        )
        return try await runExchangeStream(over: url, timeout: timeout, codec: codec, onChunk: onChunk)
    }
}
#endif
