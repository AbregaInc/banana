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

    private struct StreamState: Sendable {
        let session: DesktopPeerCrypto.Session
        var expectedSequence: UInt32 = 0
    }

    static func sealRequest(
        _ request: DesktopPeerLink.Request,
        id: String,
        challenge: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey,
        hostPQPublicKey: XWingMLKEM768X25519.PublicKey? = nil
    ) throws -> (frame: Data, session: DesktopPeerCrypto.Session) {
        guard valid(id), valid(challenge) else { throw DesktopPeerLink.Failure.invalidMessage }
        let (payload, session) = try DesktopPeerCrypto.sealRequest(
            request,
            requestID: id,
            challenge: challenge,
            clientPrivateKey: clientPrivateKey,
            hostPublicKey: hostPublicKey,
            hostPQPublicKey: hostPQPublicKey
        )
        return (try packFrame(id: id, payload: payload), session)
    }

    static func openRequest(
        frame: Data,
        id: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPQPrivateKey: XWingMLKEM768X25519.PrivateKey? = nil,
        authorize: (Data) -> DesktopPeerCrypto.PeerAuthorization
    ) throws -> DesktopPeerCrypto.OpenedRequest<DesktopPeerLink.Request> {
        let payload = try unpackFrame(frame, id: id, challenge: challenge)
        return try DesktopPeerCrypto.openRequest(
            DesktopPeerLink.Request.self,
            payload: payload,
            requestID: id,
            challenge: challenge,
            hostPrivateKey: hostPrivateKey,
            hostPQPrivateKey: hostPQPrivateKey,
            authorize: authorize
        )
    }

    static func sealResponse(
        _ response: DesktopPeerLink.Response,
        id: String,
        session: DesktopPeerCrypto.Session
    ) throws -> Data {
        guard valid(id) else { throw DesktopPeerLink.Failure.invalidMessage }
        let payload = try DesktopPeerCrypto.sealResponse(response, session: session)
        return try packFrame(id: id, payload: payload)
    }

    static func openResponse(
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

    static func sealChunk(
        _ chunk: DesktopPeerLink.Response,
        id: String,
        sequence: UInt32,
        session: DesktopPeerCrypto.Session
    ) throws -> Data {
        guard valid(id) else { throw DesktopPeerLink.Failure.invalidMessage }
        let payload = try DesktopPeerCrypto.sealChunk(chunk, sequence: sequence, session: session)
        return try packFrame(id: id, payload: payload, chunk: true)
    }

    static func openChunk(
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

    static func exchangeStream(
        _ request: DesktopPeerLink.Request,
        over url: URLRequest,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey,
        hostPQPublicKey: XWingMLKEM768X25519.PublicKey? = nil,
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
                    let (requestFrame, session) = try sealRequest(
                        request,
                        id: id,
                        challenge: challenge,
                        clientPrivateKey: clientPrivateKey,
                        hostPublicKey: hostPublicKey,
                        hostPQPublicKey: hostPQPublicKey
                    )
                    var state = StreamState(session: session)
                    try await socket.task.send(.data(requestFrame))
                    while true {
                        guard case .data(let frame) = try await socket.task.receive() else {
                            throw DesktopPeerLink.Failure.invalidMessage
                        }
                        clock.touch()
                        if frame.first == DesktopPeerCrypto.chunkPrefixByte {
                            let chunk = try openChunk(
                                frame: frame,
                                id: id,
                                expectedSequence: state.expectedSequence,
                                session: state.session
                            )
                            state.expectedSequence &+= 1
                            await onChunk(chunk)
                            continue
                        }
                        return try openResponse(frame: frame, id: id, session: state.session)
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
