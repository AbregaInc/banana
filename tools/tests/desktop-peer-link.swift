import Foundation
import Network
import Vision

@main
struct DesktopPeerLinkTest {
    @MainActor
    static func main() async throws {
        let pairing = DesktopPeerLink.Pairing()
        precondition(DesktopPeerLink.Pairing(code: pairing.code) == pairing)
        precondition(DesktopPeerLink.Pairing(code: "bad") == nil)
        let legacy = DesktopPeerLink.PairingQR(pairing: pairing, tailscaleAddress: nil)
        precondition(DesktopPeerLink.PairingQR(payload: legacy.payload)?.pairing == pairing)
        precondition(DesktopPeerLink.PairingQR(payload: legacy.payload)?.tailscaleAddress == nil)
        let qr = DesktopPeerLink.PairingQR(pairing: pairing, tailscaleAddress: "100.64.1.1")
        precondition(DesktopPeerLink.PairingQR(payload: qr.payload)?.pairing == pairing)
        precondition(DesktopPeerLink.PairingQR(payload: qr.payload)?.tailscaleAddress == "100.64.1.1")
        precondition(DesktopPeerLink.PairingQR(payload: pairing.code) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "https://example.org/" + pairing.code) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "BANANA-DESKTOP-LINK/2/" + pairing.code) == nil)
        precondition(DesktopPeerLink.PairingQR(payload: "BANANA-DESKTOP-LINK/2/" + pairing.code + ":192.0.2.1") == nil)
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

        let challenge = DesktopCloudRelay.nonce(), requestID = DesktopCloudRelay.nonce()
        let secret = "Relay sample text"
        let request = DesktopPeerLink.Request("test.echo.v1", payload: secret)
        let encrypted = try DesktopCloudRelay.seal(request, id: requestID, challenge: challenge, pairing: pairing, response: false)
        precondition(encrypted.range(of: Data(secret.utf8)) == nil)
        let opened = try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: encrypted, id: requestID,
                                                challenge: challenge, pairing: pairing, response: false)
        precondition(opened.payload == secret)
        for (otherID, otherChallenge, otherPair, direction) in [
            (DesktopCloudRelay.nonce(), challenge, pairing, false),
            (requestID, DesktopCloudRelay.nonce(), pairing, false),
            (requestID, challenge, DesktopPeerLink.Pairing(), false),
            (requestID, challenge, pairing, true)
        ] {
            let invalid = try? DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: encrypted, id: otherID,
                                                      challenge: otherChallenge, pairing: otherPair, response: direction)
            precondition(invalid == nil)
        }

        // Streaming response and chunk frame round-trip + AAD isolation checks.
        let statusChunk = DesktopPeerLink.Response(payload: "Loading model…", error: nil, kind: "status")
        let deltaChunk = DesktopPeerLink.Response(payload: "Hello", error: nil, kind: "delta")
        let finalChunk = DesktopPeerLink.Response(payload: "Hello world", error: nil, kind: "final")
        precondition(!statusChunk.isTerminal && !deltaChunk.isTerminal && finalChunk.isTerminal)
        precondition(DesktopPeerLink.Response(payload: nil, error: nil, kind: nil).isTerminal)
        precondition(DesktopPeerLink.Response(payload: nil, error: "boom", kind: "status").isTerminal)

        let sealedChunk = try DesktopCloudRelay.sealChunk(deltaChunk, id: requestID, challenge: challenge, pairing: pairing)
        precondition(sealedChunk.first == 0x2b)
        let openedChunk = try DesktopCloudRelay.openChunk(frame: sealedChunk, id: requestID, challenge: challenge, pairing: pairing)
        precondition(openedChunk == deltaChunk)
        precondition((try? DesktopCloudRelay.openChunk(frame: sealedChunk, id: DesktopCloudRelay.nonce(), challenge: challenge, pairing: pairing)) == nil)
        precondition((try? DesktopCloudRelay.openChunk(frame: sealedChunk, id: requestID, challenge: DesktopCloudRelay.nonce(), pairing: pairing)) == nil)
        precondition((try? DesktopCloudRelay.openChunk(frame: sealedChunk, id: requestID, challenge: challenge, pairing: DesktopPeerLink.Pairing())) == nil)
        // A sealed chunk cannot open as a terminal response (context AAD differs and prefix byte differs).
        precondition((try? DesktopCloudRelay.open(DesktopPeerLink.Response.self, frame: sealedChunk, id: requestID, challenge: challenge, pairing: pairing, response: true)) == nil)

        let listener = try NWListener(using: pairing.parameters())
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
                    // The wrong pairing never reaches the application protocol.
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

        print("Opening TLS connection")
        let client = try await DesktopPeerLink.open(endpoint, pairing: pairing, localOnly: false, timeout: .seconds(3))
        defer { client.cancel() }
        print("Exchanging framed request")
        let response = try await DesktopPeerLink.within(.seconds(3), connection: client) {
            try await DesktopPeerLink.send(DesktopPeerLink.Request("test.echo.v1", payload: "Test ✓"), to: client)
            return try await DesktopPeerLink.read(DesktopPeerLink.Response.self, from: client)
        }
        precondition(response.payload == "Test ✓" && response.error == nil)

        print("Exchanging streaming TLS request")
        let streamClient = try await DesktopPeerLink.open(endpoint, pairing: pairing, localOnly: false, timeout: .seconds(3))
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

        print("Checking rejected pairing")
        if let wrong = try? await DesktopPeerLink.open(endpoint, pairing: .init(), localOnly: false, timeout: .seconds(3)) {
            wrong.cancel()
            fatalError("Incorrect pairing authenticated")
        }

        print("Checking discovery cancellation")
        let cancelled = Task {
            try await DesktopPeerLink.discover(.init(), timeout: .seconds(10))
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            fatalError("Cancelled discovery returned success")
        } catch is CancellationError {}

        print("Passed pairing validation, TLS frame round trip, incorrect key rejection, Tailnet address checks and discovery cancellation.")
    }
}
