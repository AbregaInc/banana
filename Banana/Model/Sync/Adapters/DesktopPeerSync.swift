import CryptoKit
import Foundation
import Security

struct DesktopPeerRecord: Codable, Equatable, Sendable {
    enum Role: String, Codable, Equatable, Sendable {
        case host
        case client
    }

    var deviceId: String
    var name: String
    var platform: String
    var role: Role
    var publicKey: String
    var serviceName: String?
    var tailscaleAddress: String?
    var hostingEnabled: Bool?
    var revokedDeviceIDs: [String]?
    var revokedPublicKeys: [String]?
    var updatedAtMS: Int64
}

struct DesktopPeerSyncEnvelope: Codable, Equatable, Sendable {
    var v: Int
    var kid: String
    var sealed: String
    var updatedAt: Int64
}

final class DesktopPeerSyncCrypto: @unchecked Sendable {
    enum OpenResult: Equatable, Sendable {
        case ok(DesktopPeerRecord)
        case missingKey
        case invalid
    }

    static let shared = DesktopPeerSyncCrypto()
    static let maxEnvelopeFieldBytes = 250_000

    private static let service = "com.bananatheapp.desktop-peer-sync"
    private static let accountPrefix = "desktop-peer-key-v1:"

    private let lock = NSLock()
    private let keychainBacked: Bool
    private var keys: [String: SymmetricKey] = [:]

    private init() {
        self.keychainBacked = true
    }

    init(key: SymmetricKey) {
        self.keychainBacked = false
        let kid = Self.keyID(for: key)
        self.keys = [kid: key]
    }

    init(keys: [SymmetricKey]) {
        self.keychainBacked = false
        var map: [String: SymmetricKey] = [:]
        for key in keys {
            map[Self.keyID(for: key)] = key
        }
        self.keys = map
    }

    func registerTestKey(_ key: SymmetricKey) {
        guard !keychainBacked else { return }
        lock.withLock {
            keys[Self.keyID(for: key)] = key
        }
    }

    func canSeal() -> Bool {
        lock.withLock { primaryKeyLocked() != nil }
    }

    func exportPrimaryKeyBase64() -> String? {
        lock.withLock {
            guard let (_, key) = primaryKeyLocked() else { return nil }
            return key.withUnsafeBytes { Data($0) }.base64EncodedString()
        }
    }

    @discardableResult
    func importKeyBase64(_ raw: String) -> Bool {
        guard let data = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == 32 else { return false }
        let key = SymmetricKey(data: data)
        let kid = Self.keyID(for: key)
        return lock.withLock {
            if keys[kid] != nil { return true }
            if keychainBacked {
                let insertion: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: Self.service,
                    kSecAttrAccount as String: Self.accountPrefix + kid,
                    kSecAttrSynchronizable as String: true,
                    kSecUseDataProtectionKeychain as String: true,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                    kSecValueData as String: data,
                ]
                let status = SecItemAdd(insertion as CFDictionary, nil)
                if status != errSecSuccess && status != errSecDuplicateItem {
                    return false
                }
            }
            keys[kid] = key
            return true
        }
    }

    func seal(_ record: DesktopPeerRecord, recordID: String) -> DesktopPeerSyncEnvelope? {
        guard !recordID.isEmpty, recordID == DesktopPeerSyncAdapter.recordID(for: record.deviceId) else { return nil }
        guard let (kid, key) = lock.withLock({ primaryKeyLocked() }) else { return nil }
        guard let payload = try? JSONEncoder().encode(record),
              let box = try? ChaChaPoly.seal(payload, using: key, authenticating: Self.aad(recordID: recordID, keyID: kid)) else {
            return nil
        }
        let envelope = DesktopPeerSyncEnvelope(
            v: 1,
            kid: kid,
            sealed: box.combined.base64EncodedString(),
            updatedAt: record.updatedAtMS
        )
        guard let encoded = try? JSONEncoder().encode(envelope), encoded.count <= Self.maxEnvelopeFieldBytes else {
            return nil
        }
        return envelope
    }

    func open(_ envelope: DesktopPeerSyncEnvelope, recordID: String) -> OpenResult {
        guard envelope.v == 1,
              !envelope.kid.isEmpty,
              !recordID.isEmpty,
              let combined = Data(base64Encoded: envelope.sealed),
              let box = try? ChaChaPoly.SealedBox(combined: combined) else {
            return .invalid
        }
        guard let key = lock.withLock({ keyLocked(for: envelope.kid) }) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: Self.aad(recordID: recordID, keyID: envelope.kid)),
              let decoded = try? JSONDecoder().decode(DesktopPeerRecord.self, from: plaintext),
              DesktopPeerSyncAdapter.recordID(for: decoded.deviceId) == recordID else {
            return .invalid
        }
        return .ok(decoded)
    }

    private func primaryKeyLocked() -> (kid: String, key: SymmetricKey)? {
        if let kid = keys.keys.min(), let key = keys[kid] {
            return (kid, key)
        }
        guard keychainBacked else { return nil }
        reloadKeychainLocked()
        if let kid = keys.keys.min(), let key = keys[kid] {
            return (kid, key)
        }
        return createAndStoreKeychainKeyLocked()
    }

    private func keyLocked(for kid: String) -> SymmetricKey? {
        if let existing = keys[kid] { return existing }
        guard keychainBacked else { return nil }
        reloadKeychainLocked()
        return keys[kid]
    }

    private func reloadKeychainLocked() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return }
        let items: [Data]
        if let array = result as? [Data] { items = array }
        else if let single = result as? Data { items = [single] }
        else { items = [] }
        for data in items where data.count == 32 {
            let key = SymmetricKey(data: data)
            keys[Self.keyID(for: key)] = key
        }
    }

    private func createAndStoreKeychainKeyLocked() -> (kid: String, key: SymmetricKey)? {
        let key = SymmetricKey(size: .bits256)
        let kid = Self.keyID(for: key)
        let data = key.withUnsafeBytes { Data($0) }
        let insertion: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.accountPrefix + kid,
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(insertion as CFDictionary, nil)
        if status == errSecSuccess {
            keys[kid] = key
            return (kid, key)
        }
        if status == errSecDuplicateItem {
            reloadKeychainLocked()
            if let existingKid = keys.keys.min(), let existingKey = keys[existingKid] {
                return (existingKid, existingKey)
            }
        }
        return nil
    }

    private static func aad(recordID: String, keyID: String) -> Data {
        Data("banana.desktop.peer.v1:\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: $0) }
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

final class DesktopDeviceIdentity: @unchecked Sendable {
    static let shared = DesktopDeviceIdentity()

    private static let deviceIDDefaultsKey = "bananaDeviceID"
    private static let keychainAccount = "desktop-device-identity-v2"

    private let lock = NSLock()
    private let fixedDeviceID: String?
    private let keychainBacked: Bool
    private var cachedPrivateKey: Curve25519.KeyAgreement.PrivateKey?

    private init() {
        self.fixedDeviceID = nil
        self.keychainBacked = true
    }

    init(privateKey: Curve25519.KeyAgreement.PrivateKey, deviceId: String) {
        self.fixedDeviceID = deviceId
        self.keychainBacked = false
        self.cachedPrivateKey = privateKey
    }

    var deviceId: String {
        if let fixedDeviceID { return fixedDeviceID }
        return lock.withLock {
            if let existing = UserDefaults.standard.string(forKey: Self.deviceIDDefaultsKey), !existing.isEmpty {
                return existing
            }
            let generated = UUID().uuidString
            UserDefaults.standard.set(generated, forKey: Self.deviceIDDefaultsKey)
            return generated
        }
    }

    var privateKey: Curve25519.KeyAgreement.PrivateKey {
        lock.withLock {
            if let cachedPrivateKey { return cachedPrivateKey }
            if keychainBacked, let loaded = Self.loadFromKeychain() {
                cachedPrivateKey = loaded
                return loaded
            }
            let fresh = Curve25519.KeyAgreement.PrivateKey()
            if keychainBacked {
                Self.storeInKeychain(fresh)
                if let reloaded = Self.loadFromKeychain() {
                    cachedPrivateKey = reloaded
                    return reloaded
                }
            }
            cachedPrivateKey = fresh
            return fresh
        }
    }

    var publicKey: Curve25519.KeyAgreement.PublicKey {
        privateKey.publicKey
    }

    var publicKeyData: Data {
        publicKey.rawRepresentation
    }

    var publicKeyBase64: String {
        publicKeyData.base64EncodedString()
    }

    var serviceName: String {
        Self.serviceName(for: publicKeyData)
    }

    static func serviceName(for publicKeyData: Data) -> String {
        let digest = SHA256.hash(data: publicKeyData)
        return "Banana-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func keyFingerprint(_ publicKeyData: Data) -> String {
        let digest = SHA256.hash(data: publicKeyData)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static var keychainQueryBase: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "banana.beta",
            kSecAttrAccount as String: keychainAccount,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func loadFromKeychain() -> Curve25519.KeyAgreement.PrivateKey? {
        var query = keychainQueryBase
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              data.count == 32 else { return nil }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    private static func storeInKeychain(_ key: Curve25519.KeyAgreement.PrivateKey) {
        let raw = key.rawRepresentation
        let update = [kSecValueData as String: raw]
        let status = SecItemUpdate(keychainQueryBase as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insertion = keychainQueryBase.merging(update) { _, rhs in rhs }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, rhs in rhs }
            _ = SecItemAdd(insertion as CFDictionary, nil)
        }
    }
}

enum DesktopPeerCrypto {
    static let versionByte: UInt8 = 0x02
    static let chunkPrefixByte: UInt8 = 0x2b
    static let maxPayloadBytes = 4 * 1024 * 1024

    enum PeerAuthorization: Equatable, Sendable {
        case allowed
        case revoked
        case unknown
    }

    enum Failure: Error, Equatable, Sendable {
        case invalidFrame
        case invalidKey
        case decryptionFailed
        case outOfOrderChunk
    }

    struct Session: Sendable {
        let requestKey: SymmetricKey
        let responseKey: SymmetricKey
        let chunkKey: SymmetricKey
        let transcript: Data
        let clientPublicKey: Data
    }

    struct OpenedRequest<Value: Decodable>: Sendable {
        let value: Value
        let clientPublicKey: Data
        let authorization: PeerAuthorization
        let session: Session
    }

    static func sealRequest<Value: Encodable>(
        _ value: Value,
        requestID: String,
        challenge: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> (payload: Data, session: Session) {
        guard !requestID.isEmpty, !challenge.isEmpty else { throw Failure.invalidFrame }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ePub = ephemeral.publicKey.rawRepresentation
        let hostPub = hostPublicKey.rawRepresentation
        let clientPub = clientPrivateKey.publicKey.rawRepresentation

        let dhES = try ephemeral.sharedSecretFromKeyAgreement(with: hostPublicKey)
        let staticAAD = initAAD(hostPub: hostPub, ePub: ePub, challenge: challenge, requestID: requestID)
        let kInit = dhES.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: staticAAD,
            sharedInfo: Data("static".utf8),
            outputByteCount: 32
        )
        let sealedStatic = try ChaChaPoly.seal(clientPub, using: kInit, authenticating: staticAAD).combined
        guard sealedStatic.count == 60 else { throw Failure.invalidFrame }

        let dhSS = try clientPrivateKey.sharedSecretFromKeyAgreement(with: hostPublicKey)
        let session = deriveSession(
            dhES: dhES,
            dhSS: dhSS,
            hostPub: hostPub,
            clientPub: clientPub,
            ePub: ePub,
            challenge: challenge,
            requestID: requestID
        )
        let bodyData = try JSONEncoder().encode(value)
        let sealedBody = try ChaChaPoly.seal(
            bodyData,
            using: session.requestKey,
            authenticating: session.transcript + Data("request".utf8)
        ).combined

        var payload = Data([versionByte])
        payload.append(ePub)
        payload.append(sealedStatic)
        payload.append(sealedBody)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return (payload, session)
    }

    static func openRequest<Value: Decodable>(
        _ type: Value.Type,
        payload: Data,
        requestID: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        authorize: (Data) -> PeerAuthorization
    ) throws -> OpenedRequest<Value> {
        guard !requestID.isEmpty, !challenge.isEmpty,
              payload.count >= 1 + 32 + 60 + 28,
              payload.count <= maxPayloadBytes,
              payload[payload.startIndex] == versionByte else {
            throw Failure.invalidFrame
        }
        let ePubStart = payload.index(after: payload.startIndex)
        let ePubEnd = payload.index(ePubStart, offsetBy: 32)
        let staticEnd = payload.index(ePubEnd, offsetBy: 60)

        let ePub = Data(payload[ePubStart..<ePubEnd])
        let sealedStatic = Data(payload[ePubEnd..<staticEnd])
        let sealedBody = Data(payload[staticEnd..<payload.endIndex])

        let ephemeralPublicKey: Curve25519.KeyAgreement.PublicKey
        do {
            ephemeralPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ePub)
        } catch {
            throw Failure.invalidKey
        }

        let hostPub = hostPrivateKey.publicKey.rawRepresentation
        let dhES = try hostPrivateKey.sharedSecretFromKeyAgreement(with: ephemeralPublicKey)
        let staticAAD = initAAD(hostPub: hostPub, ePub: ePub, challenge: challenge, requestID: requestID)
        let kInit = dhES.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: staticAAD,
            sharedInfo: Data("static".utf8),
            outputByteCount: 32
        )

        let clientPub: Data
        let clientPublicKey: Curve25519.KeyAgreement.PublicKey
        do {
            let staticBox = try ChaChaPoly.SealedBox(combined: sealedStatic)
            clientPub = try ChaChaPoly.open(staticBox, using: kInit, authenticating: staticAAD)
            guard clientPub.count == 32 else { throw Failure.invalidKey }
            clientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPub)
        } catch {
            throw Failure.decryptionFailed
        }

        let dhSS = try hostPrivateKey.sharedSecretFromKeyAgreement(with: clientPublicKey)
        let session = deriveSession(
            dhES: dhES,
            dhSS: dhSS,
            hostPub: hostPub,
            clientPub: clientPub,
            ePub: ePub,
            challenge: challenge,
            requestID: requestID
        )

        let decoded: Value
        do {
            let bodyBox = try ChaChaPoly.SealedBox(combined: sealedBody)
            let plaintext = try ChaChaPoly.open(
                bodyBox,
                using: session.requestKey,
                authenticating: session.transcript + Data("request".utf8)
            )
            decoded = try JSONDecoder().decode(Value.self, from: plaintext)
        } catch {
            throw Failure.decryptionFailed
        }

        let authorization = authorize(clientPub)
        return OpenedRequest(
            value: decoded,
            clientPublicKey: clientPub,
            authorization: authorization,
            session: session
        )
    }

    static func sealResponse<Value: Encodable>(_ value: Value, session: Session) throws -> Data {
        let encoded = try JSONEncoder().encode(value)
        let sealed = try ChaChaPoly.seal(
            encoded,
            using: session.responseKey,
            authenticating: session.transcript + Data("response".utf8)
        ).combined
        var payload = Data([versionByte])
        payload.append(sealed)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return payload
    }

    static func openResponse<Value: Decodable>(_ type: Value.Type, payload: Data, session: Session) throws -> Value {
        guard payload.count >= 1 + 28,
              payload.count <= maxPayloadBytes,
              payload[payload.startIndex] == versionByte else {
            throw Failure.invalidFrame
        }
        do {
            let box = try ChaChaPoly.SealedBox(combined: payload.dropFirst(1))
            let plaintext = try ChaChaPoly.open(
                box,
                using: session.responseKey,
                authenticating: session.transcript + Data("response".utf8)
            )
            return try JSONDecoder().decode(Value.self, from: plaintext)
        } catch {
            throw Failure.decryptionFailed
        }
    }

    static func sealChunk<Value: Encodable>(_ value: Value, sequence: UInt32, session: Session) throws -> Data {
        let encoded = try JSONEncoder().encode(value)
        var seqBE = sequence.bigEndian
        let seqData = withUnsafeBytes(of: &seqBE) { Data($0) }
        let sealed = try ChaChaPoly.seal(
            encoded,
            using: session.chunkKey,
            authenticating: session.transcript + Data("chunk:".utf8) + seqData
        ).combined
        var payload = Data([versionByte])
        payload.append(seqData)
        payload.append(sealed)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return payload
    }

    static func openChunk<Value: Decodable>(
        _ type: Value.Type,
        payload: Data,
        expectedSequence: UInt32,
        session: Session
    ) throws -> Value {
        guard payload.count >= 1 + 4 + 28,
              payload.count <= maxPayloadBytes,
              payload[payload.startIndex] == versionByte else {
            throw Failure.invalidFrame
        }
        let seqStart = payload.index(after: payload.startIndex)
        let seqEnd = payload.index(seqStart, offsetBy: 4)
        let seqData = Data(payload[seqStart..<seqEnd])
        let sequence = seqData.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard sequence == expectedSequence else { throw Failure.outOfOrderChunk }
        do {
            let box = try ChaChaPoly.SealedBox(combined: payload[seqEnd..<payload.endIndex])
            let plaintext = try ChaChaPoly.open(
                box,
                using: session.chunkKey,
                authenticating: session.transcript + Data("chunk:".utf8) + seqData
            )
            return try JSONDecoder().decode(Value.self, from: plaintext)
        } catch {
            throw Failure.decryptionFailed
        }
    }

    static func enrollmentToken(bootstrapSecret: Data, clientPublicKey: Data, deviceId: String) -> String {
        let message = enrollmentMessage(clientPublicKey: clientPublicKey, deviceId: deviceId)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: bootstrapSecret))
        return Data(mac).base64EncodedString()
    }

    static func verifyEnrollmentToken(
        _ token: String,
        bootstrapSecret: Data,
        clientPublicKey: Data,
        deviceId: String
    ) -> Bool {
        guard bootstrapSecret.count == 32,
              let supplied = Data(base64Encoded: token.trimmingCharacters(in: .whitespacesAndNewlines)),
              supplied.count == 32 else {
            return false
        }
        let expected = Data(
            HMAC<SHA256>.authenticationCode(
                for: enrollmentMessage(clientPublicKey: clientPublicKey, deviceId: deviceId),
                using: SymmetricKey(data: bootstrapSecret)
            )
        )
        guard expected.count == supplied.count else { return false }
        let diff = zip(expected, supplied).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        return diff == 0
    }

    private static func enrollmentMessage(clientPublicKey: Data, deviceId: String) -> Data {
        var message = Data("banana-desktop-enroll-v2:".utf8)
        message.append(clientPublicKey)
        message.append(Data((":" + deviceId).utf8))
        return message
    }

    private static func initAAD(hostPub: Data, ePub: Data, challenge: String, requestID: String) -> Data {
        var data = Data(("banana-desktop-init-v2:" + challenge + ":" + requestID + ":").utf8)
        data.append(hostPub)
        data.append(ePub)
        return data
    }

    private static func deriveSession(
        dhES: SharedSecret,
        dhSS: SharedSecret,
        hostPub: Data,
        clientPub: Data,
        ePub: Data,
        challenge: String,
        requestID: String
    ) -> Session {
        var ikm = Data()
        dhES.withUnsafeBytes { ikm.append(contentsOf: $0) }
        dhSS.withUnsafeBytes { ikm.append(contentsOf: $0) }
        let rootKey = SymmetricKey(data: ikm)

        var transcript = Data("banana-desktop-v2:".utf8)
        transcript.append(hostPub)
        transcript.append(clientPub)
        transcript.append(ePub)
        transcript.append(Data((":" + challenge + ":" + requestID).utf8))

        let requestKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("request".utf8),
            outputByteCount: 32
        )
        let responseKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("response".utf8),
            outputByteCount: 32
        )
        let chunkKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("chunk".utf8),
            outputByteCount: 32
        )

        return Session(
            requestKey: requestKey,
            responseKey: responseKey,
            chunkKey: chunkKey,
            transcript: transcript,
            clientPublicKey: clientPub
        )
    }
}

@MainActor
protocol DesktopPeerSyncSource: AnyObject {
    func syncSnapshotDesktopPeers() -> [String: DesktopPeerRecord]
    func adoptSyncedDesktopPeers(_ incoming: [(id: String, record: DesktopPeerRecord)]) -> [String: SyncApplied]
    func removeSyncedDesktopPeers(_ ids: [String])
    func noteMissingDesktopPeerSyncKey()
}

enum DesktopPeerSyncAdapter {
    static let type = "core.desktopPeer"

    static func recordID(for deviceId: String) -> String {
        "peer:" + deviceId
    }

    @MainActor
    static func adapter(
        _ source: DesktopPeerSyncSource,
        crypto: DesktopPeerSyncCrypto = .shared
    ) -> BoundAdapter {
        weak var weakSource = source
        var binding = SyncBinding(
            type: type,
            snapshot: { [:] },
            items: { ids in
                guard let source = weakSource, crypto.canSeal() else { return [:] }
                var out: [String: any Encodable & Sendable] = [:]
                for (id, value) in source.syncSnapshotDesktopPeers() where ids.contains(id) {
                    out[id] = PreparedItem {
                        guard let envelope = crypto.seal(value, recordID: id) else {
                            throw SyncShapeError.missingValue
                        }
                        return try SyncShape.wrapped.encode(envelope)
                    }
                }
                return out
            },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                var decoded: [(id: String, record: DesktopPeerRecord)] = []
                var sawMissingKey = false
                for record in records {
                    guard let envelope = try? SyncShape.wrapped.decode(DesktopPeerSyncEnvelope.self, from: record.fields) else {
                        results[record.id] = .taken
                        continue
                    }
                    switch crypto.open(envelope, recordID: record.id) {
                    case .ok(let value):
                        decoded.append((id: record.id, record: value))
                    case .missingKey:
                        sawMissingKey = true
                        results[record.id] = .notYet
                    case .invalid:
                        results[record.id] = .taken
                    }
                }
                if sawMissingKey {
                    weakSource?.noteMissingDesktopPeerSyncKey()
                }
                if !decoded.isEmpty, let source = weakSource {
                    let outcomes = source.adoptSyncedDesktopPeers(decoded)
                    for (id, outcome) in outcomes { results[id] = outcome }
                    for (id, _) in decoded where results[id] == nil { results[id] = .taken }
                } else {
                    for (id, _) in decoded { results[id] = .taken }
                }
                return results
            },
            remove: { ids in
                weakSource?.removeSyncedDesktopPeers(ids)
            }
        )
        binding.snapshot = {
            guard let source = weakSource, crypto.canSeal() else { return [:] }
            var out: [String: any Encodable & Sendable] = [:]
            for (id, value) in source.syncSnapshotDesktopPeers() {
                out[id] = PreparedItem {
                    guard let envelope = crypto.seal(value, recordID: id) else {
                        throw SyncShapeError.missingValue
                    }
                    return try SyncShape.wrapped.encode(envelope)
                }
            }
            return out
        }
        binding.seedClock = { id in
            guard let source = weakSource, let item = source.syncSnapshotDesktopPeers()[id] else { return nil }
            let ms = item.updatedAtMS
            return ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1_000) : nil
        }
        return BoundAdapter("desktop peers", [binding])
    }
}
