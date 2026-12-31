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
    var whatsAppLinked: Bool? = nil
    var pqPublicKey: String? = nil

    static func whatsAppLinked(available: Bool, account: String?, sessionLost: Bool) -> Bool {
        available && !(account ?? "").isEmpty && !sessionLost
    }
}

struct DesktopHostMemory: Codable, Equatable, Sendable {
    private(set) var records: [String: DesktopPeerRecord] = [:]

    @discardableResult
    mutating func remember(_ synced: [String: DesktopPeerRecord]) -> Bool {
        let hosts = synced.filter { $0.value.role == .host }
        guard hosts != records else { return false }
        records = hosts
        return true
    }
}

typealias DesktopPeerSyncEnvelope = SyncSealedEnvelope

final class DesktopPeerSyncCrypto: Sendable {
    typealias OpenResult = SyncEnvelopeOpenResult<DesktopPeerRecord>

    static let shared = DesktopPeerSyncCrypto()
    static let maxEnvelopeFieldBytes = 250_000

    private static let service = "com.bananatheapp.desktop-peer-sync"
    private static let accountPrefix = "desktop-peer-key-v1:"

    private let store: SyncKeyStore

    private init() {
        store = SyncKeyStore(service: Self.service, accountPrefix: Self.accountPrefix,
                             preferredKeyStorageKey: "desktopPeer.sync.preferredKeyID")
    }

    convenience init(key: SymmetricKey) { self.init(keys: [key]) }
    init(keys: [SymmetricKey]) { store = SyncKeyStore(keys: keys) }

    func registerTestKey(_ key: SymmetricKey) { store.registerTestKey(key) }
    func canSeal() -> Bool { store.primaryKey() != nil }

    func exportPrimaryKeyBase64() -> String? { store.exportPrimaryKeyBase64() }

    @discardableResult
    func importKeyBase64(_ raw: String) -> Bool { store.importKeyBase64(raw) }

    func adoptAccountKeyBase64(_ raw: String) -> Bool? { store.adoptPreferredKeyBase64(raw) }

    func seal(_ record: DesktopPeerRecord, recordID: String) -> DesktopPeerSyncEnvelope? {
        guard !recordID.isEmpty, recordID == DesktopPeerSyncAdapter.recordID(for: record.deviceId) else { return nil }
        return SyncEnvelopeCodec.seal(
            record,
            using: store,
            updatedAt: record.updatedAtMS,
            maxEncodedBytes: Self.maxEnvelopeFieldBytes
        ) { keyID in
            Self.aad(recordID: recordID, keyID: keyID)
        }
    }

    func open(_ envelope: DesktopPeerSyncEnvelope, recordID: String) -> OpenResult {
        guard !recordID.isEmpty else { return .invalid }
        return SyncEnvelopeCodec.open(
            DesktopPeerRecord.self,
            envelope: envelope,
            using: store,
            associatedData: { keyID in
                Self.aad(recordID: recordID, keyID: keyID)
            },
            validate: { decoded in
                DesktopPeerSyncAdapter.recordID(for: decoded.deviceId) == recordID
            }
        )
    }

    private static func aad(recordID: String, keyID: String) -> Data {
        Data("banana.desktop.peer.v1:\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String { SyncKeyStore.keyID(for: key) }
}

final class DesktopDeviceIdentity: @unchecked Sendable {
    static let shared = DesktopDeviceIdentity()

    private static let deviceIDDefaultsKey = "bananaDeviceID"
    private static let keychainAccount = "desktop-device-identity-v2"
    private static let pqKeychainAccount = "desktop-device-identity-pq-v3"

    private let lock = NSLock()
    private let fixedDeviceID: String?
    private let keychainBacked: Bool
    private var cachedPrivateKey: Curve25519.KeyAgreement.PrivateKey?
    private var cachedPQPrivateKey: XWingMLKEM768X25519.PrivateKey?

    private init() {
        self.fixedDeviceID = nil
        self.keychainBacked = true
    }

    init(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        pqPrivateKey: XWingMLKEM768X25519.PrivateKey? = nil,
        deviceId: String
    ) {
        self.fixedDeviceID = deviceId
        self.keychainBacked = false
        self.cachedPrivateKey = privateKey
        self.cachedPQPrivateKey = pqPrivateKey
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

    var pqPrivateKey: XWingMLKEM768X25519.PrivateKey? {
        lock.withLock {
            if let cachedPQPrivateKey { return cachedPQPrivateKey }
            if keychainBacked, let loaded = Self.loadPQFromKeychain() {
                cachedPQPrivateKey = loaded
                return loaded
            }
            guard let fresh = try? XWingMLKEM768X25519.PrivateKey.generate() else { return nil }
            if keychainBacked {
                Self.storePQInKeychain(fresh)
                if let reloaded = Self.loadPQFromKeychain() {
                    cachedPQPrivateKey = reloaded
                    return reloaded
                }
            }
            cachedPQPrivateKey = fresh
            return fresh
        }
    }

    var pqPublicKey: XWingMLKEM768X25519.PublicKey? {
        pqPrivateKey?.publicKey
    }

    var pqPublicKeyData: Data? {
        pqPublicKey?.rawRepresentation
    }

    var pqPublicKeyBase64: String? {
        pqPublicKeyData?.base64EncodedString()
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

    private static func keychainQueryBase(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "banana.beta",
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func loadFromKeychain() -> Curve25519.KeyAgreement.PrivateKey? {
        var query = keychainQueryBase(account: keychainAccount)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              data.count == DesktopPeerCrypto.classicalPublicKeyBytes else { return nil }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    private static func storeInKeychain(_ key: Curve25519.KeyAgreement.PrivateKey) {
        let base = keychainQueryBase(account: keychainAccount)
        let update = [kSecValueData as String: key.rawRepresentation]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insertion = base.merging(update) { _, rhs in rhs }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, rhs in rhs }
            _ = SecItemAdd(insertion as CFDictionary, nil)
        }
    }

    private static func loadPQFromKeychain() -> XWingMLKEM768X25519.PrivateKey? {
        var query = keychainQueryBase(account: pqKeychainAccount)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        if let key = try? XWingMLKEM768X25519.PrivateKey(integrityCheckedRepresentation: data) {
            return key
        }
        return try? XWingMLKEM768X25519.PrivateKey(seedRepresentation: data, publicKey: nil)
    }

    private static func storePQInKeychain(_ key: XWingMLKEM768X25519.PrivateKey) {
        let base = keychainQueryBase(account: pqKeychainAccount)
        let update = [kSecValueData as String: key.integrityCheckedRepresentation]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insertion = base.merging(update) { _, rhs in rhs }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, rhs in rhs }
            _ = SecItemAdd(insertion as CFDictionary, nil)
        }
    }
}

enum DesktopPeerCrypto {
    enum ProtocolVersion: UInt8, Equatable, Sendable {
        case v2 = 0x02
        case v3 = 0x03
    }

    static let versionByteV2: UInt8 = ProtocolVersion.v2.rawValue
    static let versionByteV3: UInt8 = ProtocolVersion.v3.rawValue
    static let versionByte: UInt8 = versionByteV3
    static let chunkPrefixByte: UInt8 = 0x2b
    static let maxPayloadBytes = 4 * 1024 * 1024
    static let classicalPublicKeyBytes = 32
    static let pqPublicKeyBytes = 1216
    static let pqEncapsulatedBytes = 1120
    static let sealedStaticBytes = 60
    static let minCiphertextBytes = 28

    enum PeerAuthorization: Equatable, Sendable {
        case allowed
        case revoked
        case unknown
    }

    enum Failure: Error, Equatable, Sendable {
        case invalidFrame
        case unsupportedVersion
        case invalidKey
        case decryptionFailed
        case outOfOrderChunk
    }

    struct Session: Sendable {
        let protocolVersion: ProtocolVersion
        let requestKey: SymmetricKey
        let responseKey: SymmetricKey
        let chunkKey: SymmetricKey
        let transcript: Data
        let clientPublicKey: Data
    }

    struct OpenedRequest<Value: Decodable> {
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
        hostPublicKey: Curve25519.KeyAgreement.PublicKey,
        hostPQPublicKey: XWingMLKEM768X25519.PublicKey? = nil
    ) throws -> (payload: Data, session: Session) {
        guard !requestID.isEmpty, !challenge.isEmpty else { throw Failure.invalidFrame }
        if let hostPQPublicKey {
            return try sealRequestV3(
                value,
                requestID: requestID,
                challenge: challenge,
                clientPrivateKey: clientPrivateKey,
                hostPublicKey: hostPublicKey,
                hostPQPublicKey: hostPQPublicKey
            )
        }
        return try sealRequestV2(
            value,
            requestID: requestID,
            challenge: challenge,
            clientPrivateKey: clientPrivateKey,
            hostPublicKey: hostPublicKey
        )
    }

    static func openRequest<Value: Decodable>(
        _ type: Value.Type,
        payload: Data,
        requestID: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPQPrivateKey: XWingMLKEM768X25519.PrivateKey? = nil,
        authorize: (Data) -> PeerAuthorization
    ) throws -> OpenedRequest<Value> {
        guard !requestID.isEmpty, !challenge.isEmpty,
              !payload.isEmpty,
              payload.count <= maxPayloadBytes else {
            throw Failure.invalidFrame
        }
        switch payload[payload.startIndex] {
        case versionByteV3:
            guard let hostPQPrivateKey else { throw Failure.invalidKey }
            return try openRequestV3(
                type,
                payload: payload,
                requestID: requestID,
                challenge: challenge,
                hostPrivateKey: hostPrivateKey,
                hostPQPrivateKey: hostPQPrivateKey,
                authorize: authorize
            )
        case versionByteV2:
            return try openRequestV2(
                type,
                payload: payload,
                requestID: requestID,
                challenge: challenge,
                hostPrivateKey: hostPrivateKey,
                authorize: authorize
            )
        default:
            throw Failure.unsupportedVersion
        }
    }

    private static func sealRequestV3<Value: Encodable>(
        _ value: Value,
        requestID: String,
        challenge: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey,
        hostPQPublicKey: XWingMLKEM768X25519.PublicKey
    ) throws -> (payload: Data, session: Session) {
        let hostPub = hostPublicKey.rawRepresentation
        let hostPQPub = hostPQPublicKey.rawRepresentation
        let clientPub = clientPrivateKey.publicKey.rawRepresentation
        guard hostPub.count == classicalPublicKeyBytes,
              hostPQPub.count == pqPublicKeyBytes,
              clientPub.count == classicalPublicKeyBytes else {
            throw Failure.invalidKey
        }

        let encapsulation = try hostPQPublicKey.encapsulate()
        let encapsulated = encapsulation.encapsulated
        guard encapsulated.count == pqEncapsulatedBytes else { throw Failure.invalidFrame }

        let staticAAD = initAADV3(
            hostPub: hostPub,
            hostPQPub: hostPQPub,
            encapsulated: encapsulated,
            challenge: challenge,
            requestID: requestID
        )
        let kInit = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: encapsulation.sharedSecret,
            salt: staticAAD,
            info: Data("static-v3".utf8),
            outputByteCount: 32
        )
        let sealedStatic = try ChaChaPoly.seal(clientPub, using: kInit, authenticating: staticAAD).combined
        guard sealedStatic.count == sealedStaticBytes else { throw Failure.invalidFrame }

        let dhSS = try clientPrivateKey.sharedSecretFromKeyAgreement(with: hostPublicKey)
        let session = deriveSessionV3(
            kemSecret: encapsulation.sharedSecret,
            dhSS: dhSS,
            hostPub: hostPub,
            hostPQPub: hostPQPub,
            clientPub: clientPub,
            encapsulated: encapsulated,
            challenge: challenge,
            requestID: requestID
        )
        let bodyData = try JSONEncoder().encode(value)
        let sealedBody = try ChaChaPoly.seal(
            bodyData,
            using: session.requestKey,
            authenticating: session.transcript + Data("request".utf8)
        ).combined

        var payload = Data([versionByteV3])
        payload.reserveCapacity(1 + pqEncapsulatedBytes + sealedStaticBytes + sealedBody.count)
        payload.append(encapsulated)
        payload.append(sealedStatic)
        payload.append(sealedBody)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return (payload, session)
    }

    private static func openRequestV3<Value: Decodable>(
        _ type: Value.Type,
        payload: Data,
        requestID: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPQPrivateKey: XWingMLKEM768X25519.PrivateKey,
        authorize: (Data) -> PeerAuthorization
    ) throws -> OpenedRequest<Value> {
        guard payload.count >= 1 + pqEncapsulatedBytes + sealedStaticBytes + minCiphertextBytes else {
            throw Failure.invalidFrame
        }
        let encStart = payload.index(after: payload.startIndex)
        let encEnd = payload.index(encStart, offsetBy: pqEncapsulatedBytes)
        let staticEnd = payload.index(encEnd, offsetBy: sealedStaticBytes)

        let encapsulated = Data(payload[encStart..<encEnd])
        let sealedStatic = Data(payload[encEnd..<staticEnd])
        let sealedBody = Data(payload[staticEnd..<payload.endIndex])

        let hostPub = hostPrivateKey.publicKey.rawRepresentation
        let hostPQPub = hostPQPrivateKey.publicKey.rawRepresentation
        guard hostPub.count == classicalPublicKeyBytes,
              hostPQPub.count == pqPublicKeyBytes else {
            throw Failure.invalidKey
        }

        let kemSecret: SymmetricKey
        do {
            kemSecret = try hostPQPrivateKey.decapsulate(encapsulated)
        } catch {
            throw Failure.decryptionFailed
        }

        let staticAAD = initAADV3(
            hostPub: hostPub,
            hostPQPub: hostPQPub,
            encapsulated: encapsulated,
            challenge: challenge,
            requestID: requestID
        )
        let kInit = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: kemSecret,
            salt: staticAAD,
            info: Data("static-v3".utf8),
            outputByteCount: 32
        )

        let clientPub: Data
        let clientPublicKey: Curve25519.KeyAgreement.PublicKey
        do {
            let staticBox = try ChaChaPoly.SealedBox(combined: sealedStatic)
            clientPub = try ChaChaPoly.open(staticBox, using: kInit, authenticating: staticAAD)
            guard clientPub.count == classicalPublicKeyBytes else { throw Failure.invalidKey }
            clientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPub)
        } catch {
            throw Failure.decryptionFailed
        }

        let dhSS = try hostPrivateKey.sharedSecretFromKeyAgreement(with: clientPublicKey)
        let session = deriveSessionV3(
            kemSecret: kemSecret,
            dhSS: dhSS,
            hostPub: hostPub,
            hostPQPub: hostPQPub,
            clientPub: clientPub,
            encapsulated: encapsulated,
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

    private static func sealRequestV2<Value: Encodable>(
        _ value: Value,
        requestID: String,
        challenge: String,
        clientPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        hostPublicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> (payload: Data, session: Session) {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ePub = ephemeral.publicKey.rawRepresentation
        let hostPub = hostPublicKey.rawRepresentation
        let clientPub = clientPrivateKey.publicKey.rawRepresentation

        let dhES = try ephemeral.sharedSecretFromKeyAgreement(with: hostPublicKey)
        let staticAAD = initAADV2(hostPub: hostPub, ePub: ePub, challenge: challenge, requestID: requestID)
        let kInit = dhES.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: staticAAD,
            sharedInfo: Data("static".utf8),
            outputByteCount: 32
        )
        let sealedStatic = try ChaChaPoly.seal(clientPub, using: kInit, authenticating: staticAAD).combined
        guard sealedStatic.count == sealedStaticBytes else { throw Failure.invalidFrame }

        let dhSS = try clientPrivateKey.sharedSecretFromKeyAgreement(with: hostPublicKey)
        let session = deriveSessionV2(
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

        var payload = Data([versionByteV2])
        payload.append(ePub)
        payload.append(sealedStatic)
        payload.append(sealedBody)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return (payload, session)
    }

    private static func openRequestV2<Value: Decodable>(
        _ type: Value.Type,
        payload: Data,
        requestID: String,
        challenge: String,
        hostPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        authorize: (Data) -> PeerAuthorization
    ) throws -> OpenedRequest<Value> {
        guard payload.count >= 1 + classicalPublicKeyBytes + sealedStaticBytes + minCiphertextBytes else {
            throw Failure.invalidFrame
        }
        let ePubStart = payload.index(after: payload.startIndex)
        let ePubEnd = payload.index(ePubStart, offsetBy: classicalPublicKeyBytes)
        let staticEnd = payload.index(ePubEnd, offsetBy: sealedStaticBytes)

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
        let staticAAD = initAADV2(hostPub: hostPub, ePub: ePub, challenge: challenge, requestID: requestID)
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
            guard clientPub.count == classicalPublicKeyBytes else { throw Failure.invalidKey }
            clientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPub)
        } catch {
            throw Failure.decryptionFailed
        }

        let dhSS = try hostPrivateKey.sharedSecretFromKeyAgreement(with: clientPublicKey)
        let session = deriveSessionV2(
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
        var payload = Data([session.protocolVersion.rawValue])
        payload.append(sealed)
        guard payload.count <= maxPayloadBytes else { throw Failure.invalidFrame }
        return payload
    }

    static func openResponse<Value: Decodable>(_ type: Value.Type, payload: Data, session: Session) throws -> Value {
        guard payload.count >= 1 + minCiphertextBytes,
              payload.count <= maxPayloadBytes else {
            throw Failure.invalidFrame
        }
        guard payload[payload.startIndex] == session.protocolVersion.rawValue else {
            throw Failure.unsupportedVersion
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
        var payload = Data([session.protocolVersion.rawValue])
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
        guard payload.count >= 1 + 4 + minCiphertextBytes,
              payload.count <= maxPayloadBytes else {
            throw Failure.invalidFrame
        }
        guard payload[payload.startIndex] == session.protocolVersion.rawValue else {
            throw Failure.unsupportedVersion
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

    private static func appendLengthPrefixed(_ string: String, to hasher: inout SHA256) {
        let utf8 = Data(string.utf8)
        var lengthBE = UInt32(utf8.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { hasher.update(bufferPointer: $0) }
        hasher.update(data: utf8)
    }

    private static func initAADV3(
        hostPub: Data,
        hostPQPub: Data,
        encapsulated: Data,
        challenge: String,
        requestID: String
    ) -> Data {
        var hasher = SHA256()
        hasher.update(data: Data("banana-desktop-init-v3:".utf8))
        hasher.update(data: hostPub)
        hasher.update(data: hostPQPub)
        hasher.update(data: encapsulated)
        appendLengthPrefixed(challenge, to: &hasher)
        appendLengthPrefixed(requestID, to: &hasher)
        return Data(hasher.finalize())
    }

    private static func deriveSessionV3(
        kemSecret: SymmetricKey,
        dhSS: SharedSecret,
        hostPub: Data,
        hostPQPub: Data,
        clientPub: Data,
        encapsulated: Data,
        challenge: String,
        requestID: String
    ) -> Session {
        var ikm = Data()
        kemSecret.withUnsafeBytes { ikm.append(contentsOf: $0) }
        dhSS.withUnsafeBytes { ikm.append(contentsOf: $0) }
        let rootKey = SymmetricKey(data: ikm)

        var hasher = SHA256()
        hasher.update(data: Data("banana-desktop-v3:".utf8))
        hasher.update(data: hostPub)
        hasher.update(data: hostPQPub)
        hasher.update(data: clientPub)
        hasher.update(data: encapsulated)
        appendLengthPrefixed(challenge, to: &hasher)
        appendLengthPrefixed(requestID, to: &hasher)
        let transcript = Data(hasher.finalize())

        let requestKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("request-v3".utf8),
            outputByteCount: 32
        )
        let responseKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("response-v3".utf8),
            outputByteCount: 32
        )
        let chunkKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            salt: transcript,
            info: Data("chunk-v3".utf8),
            outputByteCount: 32
        )

        return Session(
            protocolVersion: .v3,
            requestKey: requestKey,
            responseKey: responseKey,
            chunkKey: chunkKey,
            transcript: transcript,
            clientPublicKey: clientPub
        )
    }

    private static func initAADV2(hostPub: Data, ePub: Data, challenge: String, requestID: String) -> Data {
        var data = Data(("banana-desktop-init-v2:" + challenge + ":" + requestID + ":").utf8)
        data.append(hostPub)
        data.append(ePub)
        return data
    }

    private static func deriveSessionV2(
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
            protocolVersion: .v2,
            requestKey: requestKey,
            responseKey: responseKey,
            chunkKey: chunkKey,
            transcript: transcript,
            clientPublicKey: clientPub
        )
    }
}

extension DesktopPeerCrypto.OpenedRequest: Sendable where Value: Sendable {}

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
        weak let weakSource = source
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
