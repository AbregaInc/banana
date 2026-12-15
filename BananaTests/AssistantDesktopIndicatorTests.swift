import XCTest

final class AssistantDesktopIndicatorTests: XCTestCase {
    func testHiddenWhenUnpairedOrDiagnostic() {
        let unpaired = AssistantDesktopIndicator.resolve(
            isPaired: false,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: true,
            isChecking: false,
            deviceName: "iPhone",
            hostName: "Noor’s Mac",
            modelName: "Gemma 4",
            routeLabel: "Local network"
        )
        XCTAssertEqual(unpaired, .hidden)

        let diagnostic = AssistantDesktopIndicator.resolve(
            isPaired: true,
            isDiagnostic: true,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: true,
            isChecking: false,
            deviceName: "iPhone",
            hostName: "Noor’s Mac"
        )
        XCTAssertEqual(diagnostic, .hidden)
    }

    func testConnectedToMacIncludesHostModelAndRoute() {
        let indicator = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: true,
            isChecking: false,
            deviceName: "iPhone",
            hostName: "Noor’s Mac",
            modelName: "Gemma 4",
            routeLabel: "Local network"
        )
        XCTAssertEqual(indicator.status, .connectedToMac)
        XCTAssertEqual(indicator.symbolName, "desktopcomputer")
        XCTAssertEqual(indicator.accessibilityLabel, "AI connection")
        XCTAssertEqual(indicator.accessibilityValue, "Connected to Noor’s Mac, Gemma 4, via Local network")
    }

    func testConnectedToMacFallsBackWhenOptionalDetailsBlank() {
        let indicator = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: true,
            isChecking: true,
            deviceName: "iPhone",
            hostName: "   ",
            modelName: "",
            routeLabel: nil
        )
        XCTAssertEqual(indicator.status, .connectedToMac)
        XCTAssertEqual(indicator.symbolName, "desktopcomputer")
        XCTAssertEqual(indicator.accessibilityValue, "Connected to Mac")
    }

    func testOnDeviceWhenMacIsReadyUsesDeviceSymbol() {
        let phone = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: false,
            hasConnectedDesktopModel: true,
            isChecking: false,
            deviceName: "iPhone",
            hostName: "Noor’s Mac"
        )
        XCTAssertEqual(phone.status, .onDeviceMacReady)
        XCTAssertEqual(phone.symbolName, "iphone")
        XCTAssertEqual(phone.accessibilityValue, "On this iPhone, Noor’s Mac ready")

        let pad = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: false,
            hasConnectedDesktopModel: true,
            isChecking: false,
            deviceName: "iPad",
            hostName: "Noor’s Mac"
        )
        XCTAssertEqual(pad.status, .onDeviceMacReady)
        XCTAssertEqual(pad.symbolName, "ipad")
        XCTAssertEqual(pad.accessibilityValue, "On this iPad, Noor’s Mac ready")
    }

    func testCheckingMacWhenUnconnectedAndProbing() {
        let checking = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: false,
            isChecking: true,
            deviceName: "iPhone",
            hostName: "Noor’s Mac"
        )
        XCTAssertEqual(checking.status, .checkingMac)
        XCTAssertEqual(checking.symbolName, "desktopcomputer")
        XCTAssertEqual(checking.accessibilityValue, "Checking Noor’s Mac connection")
    }

    func testMacUnavailableWhenNotConnectedAndNotChecking() {
        let unavailable = AssistantDesktopIndicator.resolve(
            isPaired: true,
            usesDesktopPeer: true,
            hasConnectedDesktopModel: false,
            isChecking: false,
            deviceName: "iPhone",
            hostName: "Noor’s Mac"
        )
        XCTAssertEqual(unavailable.status, .macUnavailable)
        XCTAssertEqual(unavailable.symbolName, "desktopcomputer.trianglebadge.exclamationmark")
        XCTAssertEqual(unavailable.accessibilityValue, "Noor’s Mac unavailable, on this iPhone")
    }
}
