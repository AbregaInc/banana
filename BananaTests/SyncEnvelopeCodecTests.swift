import CryptoKit
import Foundation
import XCTest

final class SyncEnvelopeCodecTests: XCTestCase {
    private struct SamplePayload: Codable, Equatable, Sendable {
        var id: String
        var body: String
    }

    func testCodecRoundTripWireSchemaAndValidationBoundaries() throws {
        let key = SymmetricKey(size: .bits256)
        let store = SyncKeyStore(keys: [key])
        let otherStore = SyncKeyStore(keys: [SymmetricKey(size: .bits256)])
        let emptyStore = SyncKeyStore(keys: [])
        let payload = SamplePayload(id: "rec-1", body: "Confidential sync content")

        let envelope = try XCTUnwrap(
            SyncEnvelopeCodec.seal(
                payload,
                using: store,
                updatedAt: 1_760_000_000_000
            ) { keyID in
                Data("test.domain.v1:rec-1:\(keyID)".utf8)
            }
        )

        XCTAssertEqual(envelope.v, 1)
        XCTAssertEqual(envelope.kid, SyncKeyStore.keyID(for: key))
        XCTAssertEqual(envelope.updatedAt, 1_760_000_000_000)

        let rawJSON = try JSONEncoder().encode(envelope)
        let decodedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rawJSON) as? [String: Any])
        XCTAssertEqual(Set(decodedObject.keys), ["v", "kid", "sealed", "updatedAt"])
        XCTAssertFalse(String(decoding: rawJSON, as: UTF8.self).contains("Confidential sync content"))

        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: envelope,
                using: store,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) },
                validate: { $0.id == "rec-1" }
            ),
            .ok(payload)
        )

        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: envelope,
                using: store,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) },
                validate: { $0.id == "different-id" }
            ),
            .invalid
        )

        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: envelope,
                using: store,
                associatedData: { Data("test.domain.v1:rec-2:\($0)".utf8) }
            ),
            .invalid
        )

        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: envelope,
                using: otherStore,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .missingKey
        )

        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: envelope,
                using: emptyStore,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .missingKey
        )

        var badVersion = envelope
        badVersion.v = 2
        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: badVersion,
                using: emptyStore,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .invalid
        )

        var emptyKid = envelope
        emptyKid.kid = ""
        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: emptyKid,
                using: store,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .invalid
        )

        var badBase64 = envelope
        badBase64.sealed = "%%%not-base64%%%"
        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: badBase64,
                using: emptyStore,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .invalid
        )

        var tampered = envelope
        var combined = try XCTUnwrap(Data(base64Encoded: tampered.sealed))
        combined[combined.count - 1] ^= 0xff
        tampered.sealed = combined.base64EncodedString()
        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: tampered,
                using: store,
                associatedData: { Data("test.domain.v1:rec-1:\($0)".utf8) }
            ),
            .invalid
        )
    }

    func testCodecSizeLimitEnforcement() throws {
        let key = SymmetricKey(size: .bits256)
        let store = SyncKeyStore(keys: [key])
        let largePayload = SamplePayload(id: "big", body: String(repeating: "a", count: 2_000))

        XCTAssertNil(
            SyncEnvelopeCodec.seal(
                largePayload,
                using: store,
                updatedAt: 1,
                maxEncodedBytes: 256
            ) { Data("test.domain.v1:big:\($0)".utf8) }
        )

        let bounded = try XCTUnwrap(
            SyncEnvelopeCodec.seal(
                largePayload,
                using: store,
                updatedAt: 1,
                maxEncodedBytes: 8_192
            ) { Data("test.domain.v1:big:\($0)".utf8) }
        )
        XCTAssertEqual(
            SyncEnvelopeCodec.open(
                SamplePayload.self,
                envelope: bounded,
                using: store,
                associatedData: { Data("test.domain.v1:big:\($0)".utf8) }
            ),
            .ok(largePayload)
        )
    }

    func testCrossSubsystemDomainIsolationWithSharedKey() throws {
        let sharedKey = SymmetricKey(size: .bits256)
        let assistantCrypto = AssistantSyncCrypto(key: sharedKey)
        let peerCrypto = DesktopPeerSyncCrypto(key: sharedKey)
        let messagingCrypto = MessagingSyncCrypto(key: sharedKey)

        let peerDeviceID = "device-iso"
        let peerRecordID = DesktopPeerSyncAdapter.recordID(for: peerDeviceID)

        let conversation = AssistantSyncedConversation(
            syncId: peerRecordID,
            title: "Isolation",
            updatedAt: 1_760_000_000_000,
            deletedAt: nil,
            messages: [
                AssistantSyncedMessage(id: "m1", role: "user", text: "Hello", timestamp: 1_760_000_000_000)
            ]
        )
        let peerRecord = DesktopPeerRecord(
            deviceId: peerDeviceID,
            name: "Noor's Mac",
            platform: "macos",
            role: .host,
            publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
            serviceName: nil,
            tailscaleAddress: nil,
            hostingEnabled: true,
            revokedDeviceIDs: nil,
            revokedPublicKeys: nil,
            updatedAtMS: 1_760_000_000_000
        )

        let assistantEnvelope = try XCTUnwrap(assistantCrypto.seal(conversation))
        let peerEnvelope = try XCTUnwrap(peerCrypto.seal(peerRecord, recordID: peerRecordID))
        let messagingEnvelope = try XCTUnwrap(
            messagingCrypto.seal(
                conversation,
                syncType: MessagingSyncAdapter.stateType,
                recordID: peerRecordID,
                updatedAt: 1_760_000_000_000
            )
        )

        XCTAssertEqual(assistantCrypto.open(assistantEnvelope, recordID: peerRecordID), .ok(conversation))
        XCTAssertEqual(peerCrypto.open(peerEnvelope, recordID: peerRecordID), .ok(peerRecord))
        XCTAssertEqual(
            messagingCrypto.open(
                AssistantSyncedConversation.self,
                envelope: messagingEnvelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: peerRecordID
            ),
            .ok(conversation)
        )

        XCTAssertEqual(peerCrypto.open(assistantEnvelope, recordID: peerRecordID), .invalid)
        XCTAssertEqual(
            messagingCrypto.open(
                AssistantSyncedConversation.self,
                envelope: assistantEnvelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: peerRecordID
            ),
            .invalid
        )

        XCTAssertEqual(assistantCrypto.open(peerEnvelope, recordID: peerRecordID), .invalid)
        XCTAssertEqual(
            messagingCrypto.open(
                DesktopPeerRecord.self,
                envelope: peerEnvelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: peerRecordID
            ),
            .invalid
        )

        XCTAssertEqual(assistantCrypto.open(messagingEnvelope, recordID: peerRecordID), .invalid)
        XCTAssertEqual(peerCrypto.open(messagingEnvelope, recordID: peerRecordID), .invalid)
    }

    func testSubsystemEnvelopeSizeLimitsAndRecordValidation() throws {
        let key = SymmetricKey(size: .bits256)
        let assistantCrypto = AssistantSyncCrypto(key: key)
        let peerCrypto = DesktopPeerSyncCrypto(key: key)
        let messagingCrypto = MessagingSyncCrypto(key: key)

        let oversizedText = String(repeating: "x", count: 220_000)

        let oversizedConversation = AssistantSyncedConversation(
            syncId: "conv-large",
            title: "Large",
            updatedAt: 1_760_000_000_000,
            deletedAt: nil,
            messages: [
                AssistantSyncedMessage(id: "m1", role: "user", text: oversizedText, timestamp: 1_760_000_000_000)
            ]
        )
        let assistantEnvelope = try XCTUnwrap(assistantCrypto.seal(oversizedConversation))
        XCTAssertGreaterThan(try JSONEncoder().encode(assistantEnvelope).count, DesktopPeerSyncCrypto.maxEnvelopeFieldBytes)
        XCTAssertEqual(assistantCrypto.open(assistantEnvelope, recordID: "conv-large"), .ok(oversizedConversation))

        let oversizedPeer = DesktopPeerRecord(
            deviceId: "device-big",
            name: oversizedText,
            platform: "macos",
            role: .host,
            publicKey: "pub",
            serviceName: nil,
            tailscaleAddress: nil,
            hostingEnabled: true,
            revokedDeviceIDs: nil,
            revokedPublicKeys: nil,
            updatedAtMS: 1_760_000_000_000
        )
        XCTAssertNil(peerCrypto.seal(oversizedPeer, recordID: DesktopPeerSyncAdapter.recordID(for: "device-big")))

        let validPeer = DesktopPeerRecord(
            deviceId: "device-1",
            name: "Mac",
            platform: "macos",
            role: .host,
            publicKey: "pub",
            serviceName: nil,
            tailscaleAddress: nil,
            hostingEnabled: true,
            revokedDeviceIDs: nil,
            revokedPublicKeys: nil,
            updatedAtMS: 1_760_000_000_000
        )
        XCTAssertNil(peerCrypto.seal(validPeer, recordID: DesktopPeerSyncAdapter.recordID(for: "device-2")))
        let peerEnvelope = try XCTUnwrap(peerCrypto.seal(validPeer, recordID: DesktopPeerSyncAdapter.recordID(for: "device-1")))
        XCTAssertEqual(peerCrypto.open(peerEnvelope, recordID: DesktopPeerSyncAdapter.recordID(for: "device-2")), .invalid)

        XCTAssertNil(
            messagingCrypto.seal(
                SamplePayload(id: "msg-big", body: oversizedText),
                syncType: MessagingSyncAdapter.stateType,
                recordID: "msg-big",
                updatedAt: 1_760_000_000_000
            )
        )
    }
}
