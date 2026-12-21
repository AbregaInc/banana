import CryptoKit
import Foundation

struct SyncSealedEnvelope: Codable, Equatable, Sendable {
    var v: Int
    var kid: String
    var sealed: String
    var updatedAt: Int64
}

enum SyncEnvelopeOpenResult<Value> {
    case ok(Value)
    case missingKey
    case invalid
}

extension SyncEnvelopeOpenResult: Equatable where Value: Equatable {}
extension SyncEnvelopeOpenResult: Sendable where Value: Sendable {}

enum SyncEnvelopeCodec {
    static let version = 1

    static func seal<Value: Encodable>(
        _ value: Value,
        using store: SyncKeyStore,
        updatedAt: Int64,
        maxEncodedBytes: Int? = nil,
        associatedData: (_ keyID: String) -> Data
    ) -> SyncSealedEnvelope? {
        guard let (kid, key) = store.primaryKey() else { return nil }
        guard let payload = try? JSONEncoder().encode(value),
              let box = try? ChaChaPoly.seal(payload, using: key, authenticating: associatedData(kid)) else {
            return nil
        }
        let envelope = SyncSealedEnvelope(
            v: version,
            kid: kid,
            sealed: box.combined.base64EncodedString(),
            updatedAt: updatedAt
        )
        if let maxEncodedBytes {
            guard let encoded = try? JSONEncoder().encode(envelope),
                  encoded.count <= maxEncodedBytes else {
                return nil
            }
        }
        return envelope
    }

    static func open<Value: Decodable>(
        _ type: Value.Type,
        envelope: SyncSealedEnvelope,
        using store: SyncKeyStore,
        associatedData: (_ keyID: String) -> Data,
        validate: ((Value) -> Bool)? = nil
    ) -> SyncEnvelopeOpenResult<Value> {
        guard envelope.v == version,
              !envelope.kid.isEmpty,
              let combined = Data(base64Encoded: envelope.sealed),
              let box = try? ChaChaPoly.SealedBox(combined: combined) else {
            return .invalid
        }
        guard let key = store.key(for: envelope.kid) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: associatedData(envelope.kid)),
              let decoded = try? JSONDecoder().decode(Value.self, from: plaintext) else {
            return .invalid
        }
        if let validate, !validate(decoded) {
            return .invalid
        }
        return .ok(decoded)
    }
}
