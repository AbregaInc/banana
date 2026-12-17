#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import CryptoKit
import Foundation
import Network
import Security

struct DesktopHostRetry: Equatable, Sendable {
    private(set) var failures = 0

    mutating func failed() -> TimeInterval {
        failures += 1
        return min(5 * pow(2, Double(failures - 1)), 300)
    }

    mutating func started() {
        failures = 0
    }
}

enum DesktopHostFeature: String, Codable, Sendable {
    case assistant
    case whatsApp
}

enum DesktopHostOrder {
    static func order(_ hosts: [String], answered: String?, chosen: String?,
                      offering: Set<String> = [], lacking: Set<String> = []) -> [String] {
        var ordered: [String] = []
        let preferred = [answered].compactMap { $0 } + hosts.filter(offering.contains) + [chosen].compactMap { $0 } + hosts
        for id in preferred where hosts.contains(id) && !ordered.contains(id) {
            ordered.append(id)
        }
        return ordered.filter { !lacking.contains($0) } + ordered.filter(lacking.contains)
    }
}

enum DesktopHostAddress {
    static func away(own: String?, configured: String?, claimed: Set<String>) -> String? {
        if let own, DesktopPeerLink.tailnetEndpoint(own) != nil { return own }
        guard let configured, DesktopPeerLink.tailnetEndpoint(configured) != nil, !claimed.contains(configured) else { return nil }
        return configured
    }
}

enum DesktopPeerLink {
    static let port = NWEndpoint.Port(rawValue: 47979)!
    static let serviceType = "_banana-link._tcp"
    private static let limit = 4 * 1024 * 1024

    static let disconnectedByHostError = "This device was disconnected on your Mac."
    static let unauthorizedError = "This device is not authorized on your Mac."

    struct HostTarget: Equatable, Sendable {
        let hostDeviceId: String
        let hostName: String
        let hostPublicKey: Data

        var serviceName: String {
            DesktopDeviceIdentity.serviceName(for: hostPublicKey)
        }
    }

    struct EnrollmentRequest: Codable, Equatable, Sendable {
        let deviceId: String
        let name: String
        let platform: String
        let token: String
    }

    struct EnrollmentResponse: Codable, Equatable, Sendable {
        let hostDeviceId: String
        let hostName: String
        let tailscaleAddress: String?
    }

    struct Pairing: Equatable, Sendable {
        let key: Data

        init() {
            key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }

        init?(code: String) {
            guard let value = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)),
                  value.count == 32 else { return nil }
            key = value
        }

        var code: String { key.base64EncodedString() }
        var serviceName: String { "Banana-" + SHA256.hash(data: key).prefix(12).map { String(format: "%02x", $0) }.joined() }
        func parameters(localOnly: Bool = false) -> NWParameters {
            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00a8)!)
            let psk = key.withUnsafeBytes { DispatchData(bytes: $0)._bridgeToObjectiveC() }
            let identity = Data("banana-peer-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0)._bridgeToObjectiveC() }
            sec_protocol_options_add_pre_shared_key(options, psk, identity)
            let parameters = NWParameters(tls: tls, tcp: .init())
            if localOnly {
                parameters.prohibitedInterfaceTypes = [.cellular, .other]
            }
            return parameters
        }
    }

    struct PairingQR: Equatable, Sendable {
        private static let v3Prefix = "BANANA-DESKTOP-LINK/3/"
        let hostPublicKey: Data
        let bootstrapSecret: Data
        let tailscaleAddress: String?

        init?(hostPublicKey: Data, bootstrapSecret: Data, tailscaleAddress: String?) {
            guard hostPublicKey.count == 32, bootstrapSecret.count == 32 else { return nil }
            self.hostPublicKey = hostPublicKey
            self.bootstrapSecret = bootstrapSecret
            self.tailscaleAddress = tailscaleAddress.flatMap { tailnetEndpoint($0) == nil ? nil : $0 }
        }

        init?(payload: String) {
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix(Self.v3Prefix) else { return nil }
            let body = String(trimmed.dropFirst(Self.v3Prefix.count))
            let parts = body.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 || parts.count == 3,
                  let pub = Data(base64Encoded: parts[0]), pub.count == 32,
                  let secret = Data(base64Encoded: parts[1]), secret.count == 32 else {
                return nil
            }
            let ip: String?
            if parts.count == 3 {
                guard tailnetEndpoint(parts[2]) != nil else { return nil }
                ip = parts[2]
            } else {
                ip = nil
            }
            self.init(hostPublicKey: pub, bootstrapSecret: secret, tailscaleAddress: ip)
        }

        init?(manualCode: String) {
            let trimmed = manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix(Self.v3Prefix) {
                self.init(payload: trimmed)
                return
            }
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2,
                  let pub = Data(base64Encoded: parts[0]), pub.count == 32,
                  let secret = Data(base64Encoded: parts[1]), secret.count == 32 else {
                return nil
            }
            self.init(hostPublicKey: pub, bootstrapSecret: secret, tailscaleAddress: nil)
        }

        var manualCode: String {
            hostPublicKey.base64EncodedString() + ":" + bootstrapSecret.base64EncodedString()
        }

        var payload: String {
            guard let tailscaleAddress else { return Self.v3Prefix + manualCode }
            return Self.v3Prefix + manualCode + ":" + tailscaleAddress
        }
    }

    struct Request: Codable {
        let version: Int
        let operation: String
        let payload: String?
        init(_ operation: String, payload: String? = nil) {
            self.version = 1
            self.operation = operation
            self.payload = payload
        }
    }

    struct Response: Codable, Equatable, Sendable {
        let payload: String?
        let error: String?
        var kind: String? = nil

        var isTerminal: Bool { kind == nil || kind == "final" || error != nil }
    }

    enum Route: String { case local = "Local network", tailscale = "Tailscale", cloud = "Banana Cloud" }

    enum Failure: LocalizedError {
        case unavailable, timeout, invalidMessage, incompatible, busy
        case rejected(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: "Can’t reach your Mac. Make sure Banana is open."
            case .timeout: "Your Mac didn’t respond in time."
            case .invalidMessage: "The desktop link received an invalid message."
            case .incompatible: "Update Banana on both devices."
            case .busy: "Your Mac is busy. Try again in a moment."
            case let .rejected(reason): reason
            }
        }
    }

    static func tailnetEndpoint(_ input: String) -> NWEndpoint? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = IPv4Address(value) else { return nil }
        let bytes = Array(address.rawValue)
        guard bytes[0] == 100, (64...127).contains(bytes[1]) else { return nil }
        return .hostPort(host: .ipv4(address), port: port)
    }

    static func tailscaleFallback(address: String, preference: Bool?) -> String? {
        guard preference != false, tailnetEndpoint(address) != nil else { return nil }
        return address
    }

    static func tcpParameters(localOnly: Bool = false) -> NWParameters {
        let parameters = NWParameters.tcp
        if localOnly {
            parameters.prohibitedInterfaceTypes = [.cellular, .other]
        }
        return parameters
    }

    static func routeForRemoteEndpoint(_ endpoint: NWEndpoint?) -> Route {
        guard case let .hostPort(host, _) = endpoint else { return .local }
        switch host {
        case .ipv4(let address):
            let bytes = Array(address.rawValue)
            return bytes.count == 4 && bytes[0] == 100 && (64...127).contains(bytes[1]) ? .tailscale : .local
        case .ipv6(let address):
            let bytes = Array(address.rawValue)
            if bytes.count == 16 && bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
                return bytes[12] == 100 && (64...127).contains(bytes[13]) ? .tailscale : .local
            }
            return .local
        default:
            return .local
        }
    }

    @MainActor static func connect(to target: HostTarget, tailscaleAddress: String?,
                                  cloudFallback: Bool,
                                  localHeadStart: Duration = .milliseconds(350)) async throws -> (NWConnection, Route)? {
        try await connect(serviceName: target.serviceName, tailscaleAddress: tailscaleAddress, cloudFallback: cloudFallback, localHeadStart: localHeadStart) {
            tcpParameters(localOnly: $0)
        }
    }

    @MainActor static func connect(to pairing: Pairing, tailscaleAddress: String?,
                                  cloudFallback: Bool,
                                  localHeadStart: Duration = .milliseconds(350)) async throws -> (NWConnection, Route)? {
        try await connect(serviceName: pairing.serviceName, tailscaleAddress: tailscaleAddress, cloudFallback: cloudFallback, localHeadStart: localHeadStart) {
            pairing.parameters(localOnly: $0)
        }
    }

    @MainActor private static func connect(serviceName: String, tailscaleAddress: String?,
                                          cloudFallback: Bool, localHeadStart: Duration,
                                          parameters: @escaping (Bool) -> NWParameters) async throws -> (NWConnection, Route)? {
        if tailscaleAddress == nil {
            if let endpoint = try await discover(serviceName: serviceName, timeout: .seconds(2)) {
                do {
                    let connection = try await open(endpoint, parameters: parameters(true), localOnly: true, timeout: .seconds(4))
                    return (connection, .local)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard cloudFallback else { throw error }
                    return nil
                }
            }
            return nil
        }

        let tailEndpoint = tailscaleAddress.flatMap(tailnetEndpoint)
        guard let tailEndpoint else {
            if let endpoint = try await discover(serviceName: serviceName, timeout: .seconds(2)) {
                let connection = try await open(endpoint, parameters: parameters(true), localOnly: true, timeout: .seconds(4))
                return (connection, .local)
            }
            return nil
        }

        enum AttemptOutcome: @unchecked Sendable {
            case connected(NWConnection, Route)
            case failed(Error)
            case none
        }

        return try await withThrowingTaskGroup(of: AttemptOutcome.self) { group in
            group.addTask { @MainActor in
                do {
                    guard let endpoint = try await discover(serviceName: serviceName, timeout: .seconds(2)) else { return .none }
                    let connection = try await open(endpoint, parameters: parameters(true), localOnly: true, timeout: .seconds(4))
                    return .connected(connection, .local)
                } catch is CancellationError {
                    return .none
                } catch {
                    return .failed(error)
                }
            }
            group.addTask { @MainActor in
                do {
                    try await Task.sleep(for: localHeadStart)
                    let connection = try await open(tailEndpoint, parameters: parameters(false), localOnly: false, timeout: .seconds(4))
                    return .connected(connection, .tailscale)
                } catch is CancellationError {
                    return .none
                } catch {
                    return .failed(error)
                }
            }

            var winner: (NWConnection, Route)?
            var lastError: Error?
            while let outcome = try await group.next() {
                switch outcome {
                case let .connected(connection, route):
                    if winner == nil {
                        winner = (connection, route)
                        group.cancelAll()
                    } else {
                        connection.cancel()
                    }
                case let .failed(error):
                    lastError = error
                case .none:
                    break
                }
            }
            if Task.isCancelled {
                winner?.0.cancel()
                throw CancellationError()
            }
            if let winner { return winner }
            if cloudFallback { return nil }
            if let lastError { throw lastError }
            return nil
        }
    }

    @MainActor static func discover(_ pairing: Pairing, timeout: Duration) async throws -> NWEndpoint? {
        try await discover(serviceName: pairing.serviceName, timeout: timeout)
    }

    @MainActor static func discover(serviceName: String, timeout: Duration) async throws -> NWEndpoint? {
        try Task.checkCancellation()
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular, .other]
        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: "local."), using: parameters)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var deadline: Task<Void, Never>?
                var finished = false
                let finish: (Result<NWEndpoint?, Error>) -> Void = { result in
                    guard !finished else { return }
                    finished = true
                    deadline?.cancel()
                    browser.stateUpdateHandler = nil
                    browser.browseResultsChangedHandler = nil
                    browser.cancel()
                    continuation.resume(with: result)
                }
                browser.browseResultsChangedHandler = { results, _ in
                    for result in results {
                        if case .service(let name, _, _, _) = result.endpoint, name == serviceName {
                            finish(.success(result.endpoint))
                            return
                        }
                    }
                }
                browser.stateUpdateHandler = { state in
                    switch state {
                    case .failed(let error): finish(.failure(error))
                    case .cancelled: finish(.failure(CancellationError()))
                    default: break
                    }
                }
                deadline = Task {
                    do { try await Task.sleep(for: timeout) }
                    catch { return }
                    finish(.success(nil))
                }
                browser.start(queue: .main)
            }
        } onCancel: {
            browser.cancel()
        }
    }

    @MainActor static func open(_ endpoint: NWEndpoint, pairing: Pairing, localOnly: Bool,
                                timeout: Duration) async throws -> NWConnection {
        try await open(endpoint, parameters: pairing.parameters(localOnly: localOnly), localOnly: localOnly, timeout: timeout)
    }

    @MainActor static func open(_ endpoint: NWEndpoint, parameters: NWParameters, localOnly: Bool,
                                timeout: Duration) async throws -> NWConnection {
        final class OpenState: @unchecked Sendable {
            private let lock = NSLock()
            private var cancelled = false
            private var settled = false
            private var continuation: CheckedContinuation<Void, Error>?
            private weak var connection: NWConnection?

            init(_ connection: NWConnection) { self.connection = connection }

            func attach(_ cont: CheckedContinuation<Void, Error>) {
                let stop = lock.withLock { () -> Bool in
                    if cancelled || settled { return true }
                    continuation = cont
                    return false
                }
                if stop {
                    connection?.cancel()
                    cont.resume(throwing: CancellationError())
                }
            }

            func finish(_ result: Result<Void, Error>) {
                let (cont, shouldCancel) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, Bool) in
                    guard !settled else { return (nil, false) }
                    settled = true
                    let c = continuation
                    continuation = nil
                    return (c, cancelled)
                }
                if shouldCancel {
                    connection?.cancel()
                    cont?.resume(throwing: CancellationError())
                } else {
                    cont?.resume(with: result)
                }
            }

            func cancel() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                    cancelled = true
                    guard !settled else { return nil }
                    settled = true
                    let c = continuation
                    continuation = nil
                    return c
                }
                connection?.cancel()
                cont?.resume(throwing: CancellationError())
            }
        }

        try Task.checkCancellation()
        let connection = NWConnection(to: endpoint, using: parameters)
        let state = OpenState(connection)
        do {
            try await within(timeout, connection: connection) {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        state.attach(continuation)
                        connection.stateUpdateHandler = { update in
                            switch update {
                            case .ready:
                                connection.stateUpdateHandler = nil
                                state.finish(.success(()))
                            case .failed(let error):
                                connection.stateUpdateHandler = nil
                                state.finish(.failure(error))
                            case .cancelled:
                                connection.stateUpdateHandler = nil
                                state.finish(.failure(CancellationError()))
                            default: break
                            }
                        }
                        connection.start(queue: .main)
                    }
                } onCancel: {
                    state.cancel()
                }
            }
            try Task.checkCancellation()
            if localOnly, let path = connection.currentPath {
                if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                    return connection
                }
                #if targetEnvironment(simulator)
                if path.usesInterfaceType(.loopback) {
                    return connection
                }
                #endif
            }
            if !localOnly { return connection }
            throw Failure.unavailable
        } catch {
            connection.cancel()
            throw error
        }
    }

    @MainActor static func within<Value: Sendable>(_ timeout: Duration, connection: NWConnection,
                                                  _ work: @escaping @MainActor @Sendable () async throws -> Value) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Value.self) { group in
                group.addTask { try await work() }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw Failure.timeout
                }
                defer { group.cancelAll() }
                do {
                    guard let result = try await group.next() else { throw Failure.unavailable }
                    return result
                } catch {
                    connection.cancel()
                    throw error
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    static func sendData(_ data: Data, to connection: NWConnection) async throws {
        guard data.count <= limit else { throw Failure.invalidMessage }
        var length = UInt32(data.count).bigEndian
        var message = withUnsafeBytes(of: &length) { Data($0) }
        message.append(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: message, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    static func readData(from connection: NWConnection) async throws -> Data {
        let header = try await read(4, from: connection)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...limit).contains(length) else { throw Failure.invalidMessage }
        return try await read(length, from: connection)
    }

    static func send<T: Encodable>(_ value: T, to connection: NWConnection) async throws {
        try await sendData(try JSONEncoder().encode(value), to: connection)
    }

    static func read<T: Decodable>(_ type: T.Type, from connection: NWConnection) async throws -> T {
        return try JSONDecoder().decode(type, from: try await readData(from: connection))
    }

    private static func read(_ length: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, data.count == length { continuation.resume(returning: data) }
                else { continuation.resume(throwing: Failure.unavailable) }
            }
        }
    }
}
#endif
