import XCTest

final class DesktopLinkSettingsTests: XCTestCase {
    func testLocalModelCapacitySummaryUsesPlainLanguageWithoutJargon() {
        let appleCapacity = LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: true,
            contextWindow: 32_768
        )
        let missingManifestCapacity = LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: false,
            contextWindow: nil
        )
        let smallCapacity = LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: false,
            contextWindow: 4_096
        )
        let mediumCapacity = LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: false,
            contextWindow: 8_192
        )
        let largeCapacity = LocalModelSettingsPresentation.capacitySummary(
            usesAppleIntelligence: false,
            contextWindow: 32_768
        )

        XCTAssertEqual(appleCapacity, "Standard conversations")
        XCTAssertEqual(missingManifestCapacity, "Standard conversations")
        XCTAssertEqual(smallCapacity, "Standard conversations")
        XCTAssertEqual(mediumCapacity, "Extended conversations")
        XCTAssertEqual(largeCapacity, "Long conversations")

        for label in [appleCapacity, missingManifestCapacity, smallCapacity, mediumCapacity, largeCapacity] {
            XCTAssertFalse(label.contains("mlx-serve"))
            XCTAssertFalse(label.contains("Python MLX"))
            XCTAssertFalse(label.contains("tokens"))
            XCTAssertFalse(label.contains("tok/s"))
        }
    }

    func testLocalModelDiagnosticsFormatting() {
        XCTAssertEqual(
            LocalModelSettingsPresentation.engineLabel(
                usesAppleIntelligence: true,
                serverModel: "mlxserve/gemma-4-26b-a4b-it-4bit",
                supportsMlxServe: true
            ),
            "Apple Intelligence"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.engineLabel(
                usesAppleIntelligence: false,
                serverModel: nil,
                supportsMlxServe: true
            ),
            "Apple Intelligence"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.engineLabel(
                usesAppleIntelligence: false,
                serverModel: "mlxserve/gemma-4-26b-a4b-it-4bit",
                supportsMlxServe: true
            ),
            "mlx-serve"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.engineLabel(
                usesAppleIntelligence: false,
                serverModel: "locals/qwen3.5-4b-4bit",
                supportsMlxServe: false
            ),
            "Python MLX"
        )

        XCTAssertEqual(
            LocalModelSettingsPresentation.contextLabel(usesAppleIntelligence: true, contextWindow: 32_768),
            "4K tokens"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.contextLabel(usesAppleIntelligence: false, contextWindow: nil),
            "4K tokens"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.contextLabel(usesAppleIntelligence: false, contextWindow: 32_768),
            "32K tokens"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.contextLabel(usesAppleIntelligence: false, contextWindow: 512),
            "512 tokens"
        )

        XCTAssertEqual(
            LocalModelSettingsPresentation.metricsSummary(decodeTokensPerSecond: nil, ttftMs: nil, cachedPromptTokens: 0, totalMs: 921),
            "921 ms total"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.metricsSummary(
                decodeTokensPerSecond: 42.6,
                ttftMs: 180,
                cachedPromptTokens: 256
            ),
            "43 tok/s · 180 ms first token · 256 cached"
        )
        XCTAssertEqual(
            LocalModelSettingsPresentation.metricsSummary(
                decodeTokensPerSecond: nil,
                ttftMs: 95,
                cachedPromptTokens: 0
            ),
            "95 ms first token"
        )
    }

    func testTailscaleAddressValidationAcceptsValidRangeAndRejectsMalformedInput() {
        XCTAssertEqual(TailscaleAddressValidation.validate(""), .valid(""))
        XCTAssertEqual(TailscaleAddressValidation.validate("   "), .valid(""))
        XCTAssertEqual(TailscaleAddressValidation.validate("100.64.0.10"), .valid("100.64.0.10"))
        XCTAssertEqual(TailscaleAddressValidation.validate("  100.127.255.255 \n"), .valid("100.127.255.255"))
        XCTAssertEqual(TailscaleAddressValidation.validate("100.64.0.0"), .valid("100.64.0.0"))

        let invalidInputs = [
            "100,64,0,10",
            "192.168.1.10",
            "100.63.255.255",
            "100.128.0.1",
            "100.64.0.999",
            "mac.tailnet.ts.net",
            "not-an-ip",
        ]
        for input in invalidInputs {
            XCTAssertEqual(
                TailscaleAddressValidation.validate(input),
                .invalid(TailscaleAddressValidation.formatGuidance),
                "Expected invalid result for \(input)"
            )
        }
    }

    func testSectionScopedErrorStateTransitions() {
        var state = DesktopLinkErrorState()
        XCTAssertTrue(state.isEmpty)

        state.set("Connection timed out.", in: .connectedMac, recovery: .retryConnectionCheck)
        state.set(TailscaleAddressValidation.formatGuidance, in: .awayFromHome, recovery: .dismissOnly)
        state.set("No Banana Mac pairing code found in this photo.", in: .manualPairing, recovery: .dismissOnly)
        state.set("Could not update login item.", in: .thisMac, recovery: .retryLaunchAtLogin(enabled: true))

        XCTAssertFalse(state.isEmpty)
        XCTAssertEqual(
            state[.connectedMac],
            DesktopLinkSectionError(
                section: .connectedMac,
                message: "Connection timed out.",
                recovery: .retryConnectionCheck
            )
        )
        XCTAssertEqual(
            state[.awayFromHome],
            DesktopLinkSectionError(
                section: .awayFromHome,
                message: TailscaleAddressValidation.formatGuidance,
                recovery: .dismissOnly
            )
        )
        XCTAssertEqual(
            state[.manualPairing],
            DesktopLinkSectionError(
                section: .manualPairing,
                message: "No Banana Mac pairing code found in this photo.",
                recovery: .dismissOnly
            )
        )
        XCTAssertEqual(
            state[.thisMac],
            DesktopLinkSectionError(
                section: .thisMac,
                message: "Could not update login item.",
                recovery: .retryLaunchAtLogin(enabled: true)
            )
        )

        state.set(
            "Allow camera access in Settings to scan, or enter the pairing code.",
            in: .manualPairing,
            recovery: .openSettings
        )
        XCTAssertEqual(state[.manualPairing]?.recovery, .openSettings)
        XCTAssertEqual(state[.connectedMac]?.message, "Connection timed out.")

        state.clear(.awayFromHome)
        XCTAssertNil(state[.awayFromHome])
        XCTAssertNotNil(state[.connectedMac])
        XCTAssertNotNil(state[.manualPairing])
        XCTAssertNotNil(state[.thisMac])

        state.clearAll()
        XCTAssertTrue(state.isEmpty)
        XCTAssertNil(state[.connectedMac])
        XCTAssertNil(state[.manualPairing])
        XCTAssertNil(state[.thisMac])
    }
}
