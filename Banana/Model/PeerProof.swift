import Foundation

enum PeerProof {
    static func message(nonce: Data, challenger: String, responder: String) -> Data {
        var message = Data("banana-peer-proof-v3|".utf8)
        message.append(nonce)
        for name in [challenger, responder] {
            let bytes = Data(name.utf8)
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { message.append(contentsOf: $0) }
            message.append(bytes)
        }
        return message
    }
}
