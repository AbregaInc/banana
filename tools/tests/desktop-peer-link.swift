import CryptoKit
import Foundation
import Network
import Vision

@main
struct DesktopPeerLinkTest {
    @MainActor
    static func main() async throws {
        let hostKey = Curve25519.KeyAgreement.PrivateKey()
        let bootstrapSecret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        guard let qrNoTS = DesktopPeerLink.PairingQR(
            hostPublicKey: hostKey.publicKey.rawRepresentation,
            bootstrapSecret: bootstrapSecret,
            tailscaleAddress: nil
        ) else {
            fatalError("Could not build PairingQR without Tailscale address")
        }
        precondition(DesktopPeerLink.PairingQR(payload: qrNoTS.payload) == qrNoTS)
        precondition(DesktopPeerLink.PairingQR(manualCode: qrNoTS.manualCode) == qrNoTS)
        guard let qr = DesktopPeerLink.PairingQR(
            hostPublicKey: hostKey.publicKey.rawRepresentation,
            bootstrapSecret: bootstrapSecret,
            tailscaleAddress: "100.64.1.1"
        ) else {
            fatalError("Could not build PairingQR with Tailscale address")
        }
        precondition(DesktopPeerLink.PairingQR(payload: qr.payload) == qr)
        precondition(DesktopPeerLink.PairingQR(payload: qr.payload)?.tailscaleAddress == "100.64.1.1")
        precondition(DesktopPeerLink.PairingQR(payload: qrNoTS.manualCode) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "https://example.org/" + qrNoTS.manualCode) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "BANANA-DESKTOP-LINK/2/" + qrNoTS.manualCode) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "BANANA-DESKTOP-LINK/3/" + qrNoTS.manualCode + ":192.0.2.1") == nil)

        guard let image = DesktopPairingQRCode.image(for: qr.payload) else {
            fatalError("Mac did not render the pairing code")
        }
        let scan = VNDetectBarcodesRequest()
        scan.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([scan])
        precondition(scan.results?.first?.payloadStringValue == qr.payload)

        precondition(DesktopPeerLink.tailnetEndpoint("100.64.1.1") != nil)
        precondition(DesktopPeerLink.tailnetEndpoint("100.127.255.254") != nil)
        for invalid in ["127.0.0.1", "100.63.1.1", "100.128.1.1", "example.org", "100.64.1.1:443"] {
            precondition(DesktopPeerLink.tailnetEndpoint(invalid) == nil)
        }

        let address = "100.64.1.1"
        precondition(DesktopPeerLink.tailscaleFallback(address: address, preference: nil) == address)
        precondition(DesktopPeerLink.tailscaleFallback(address: address, preference: true) == address)
        precondition(DesktopPeerLink.tailscaleFallback(address: address, preference: false) == nil)
        precondition(DesktopPeerLink.tailscaleFallback(address: "", preference: true) == nil)
        precondition(DesktopPeerLink.tailscaleFallback(address: "192.0.2.1", preference: nil) == nil)

        let statusChunk = DesktopPeerLink.Response(payload: "Loading model…", error: nil, kind: "status")
        let deltaChunk = DesktopPeerLink.Response(payload: "Hello", error: nil, kind: "delta")
        let finalChunk = DesktopPeerLink.Response(payload: "Hello world", error: nil, kind: "final")
        precondition(!statusChunk.isTerminal && !deltaChunk.isTerminal && finalChunk.isTerminal)
        precondition(DesktopPeerLink.Response(payload: nil, error: nil, kind: nil).isTerminal)
        precondition(DesktopPeerLink.Response(payload: nil, error: "boom", kind: "status").isTerminal)

        let listener = try NWListener(using: DesktopPeerLink.tcpParameters())
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            Task { @MainActor in
                defer { connection.cancel() }
                do {
                    let request = try await DesktopPeerLink.within(.seconds(3), connection: connection) {
                        try await DesktopPeerLink.read(DesktopPeerLink.Request.self, from: connection)
                    }
                    if request.operation == "test.stream.v1" {
                        try await DesktopPeerLink.send(DesktopPeerLink.Response(payload: "Waiting…", error: nil, kind: "status"), to: connection)
                        try await DesktopPeerLink.send(DesktopPeerLink.Response(payload: "Te", error: nil, kind: "delta"), to: connection)
                        try await DesktopPeerLink.send(DesktopPeerLink.Response(payload: request.payload, error: nil, kind: "final"), to: connection)
                        return
                    }
                    precondition(request.version == 1 && request.operation == "test.echo.v1")
                    try await DesktopPeerLink.send(DesktopPeerLink.Response(payload: request.payload, error: nil), to: connection)
                } catch {
                }
            }
        }
        listener.start(queue: .main)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while (listener.port == nil || listener.port == .any) && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let port = listener.port, port != .any else { throw DesktopPeerLink.Failure.unavailable }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)

        let client = try await DesktopPeerLink.open(endpoint, parameters: DesktopPeerLink.tcpParameters(), localOnly: false, timeout: .seconds(3))
        defer { client.cancel() }
        let response = try await DesktopPeerLink.within(.seconds(3), connection: client) {
            try await DesktopPeerLink.send(DesktopPeerLink.Request("test.echo.v1", payload: "Test ✓"), to: client)
            return try await DesktopPeerLink.read(DesktopPeerLink.Response.self, from: client)
        }
        precondition(response.payload == "Test ✓" && response.error == nil)

        let streamClient = try await DesktopPeerLink.open(endpoint, parameters: DesktopPeerLink.tcpParameters(), localOnly: false, timeout: .seconds(3))
        defer { streamClient.cancel() }
        try await DesktopPeerLink.send(DesktopPeerLink.Request("test.stream.v1", payload: "Done ✓"), to: streamClient)
        var frames: [DesktopPeerLink.Response] = []
        while true {
            let f = try await DesktopPeerLink.within(.seconds(3), connection: streamClient) {
                try await DesktopPeerLink.read(DesktopPeerLink.Response.self, from: streamClient)
            }
            frames.append(f)
            if f.isTerminal { break }
        }
        precondition(frames.map(\.kind) == ["status", "delta", "final"])
        precondition(frames.last?.payload == "Done ✓")

        let cancelled = Task {
            try await DesktopPeerLink.discover(serviceName: "Banana-000000000000000000000000", timeout: .seconds(10))
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            fatalError("Cancelled discovery returned success")
        } catch is CancellationError {}

        print("Passed QR validation, framed TCP round trip, Tailnet address checks and discovery cancellation.")
    }
}
