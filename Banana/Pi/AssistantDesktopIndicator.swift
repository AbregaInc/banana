import Foundation

enum AssistantDesktopConnectionStatus: Equatable, Sendable {
    case hidden
    case connectedToMac
    case onDeviceMacReady
    case checkingMac
    case macUnavailable
}

struct AssistantDesktopIndicator: Equatable, Sendable {
    let status: AssistantDesktopConnectionStatus
    let symbolName: String
    let accessibilityLabel: String
    let accessibilityValue: String

    static let hidden = AssistantDesktopIndicator(
        status: .hidden,
        symbolName: "",
        accessibilityLabel: "",
        accessibilityValue: ""
    )

    static func resolve(
        isPaired: Bool,
        isDiagnostic: Bool = false,
        usesDesktopPeer: Bool,
        hasConnectedDesktopModel: Bool,
        isChecking: Bool,
        deviceName: String,
        hostName: String? = nil,
        modelName: String? = nil,
        routeLabel: String? = nil
    ) -> AssistantDesktopIndicator {
        guard isPaired, !isDiagnostic else { return .hidden }

        let targetName = hostName.flatMap { trimmed($0) } ?? "Mac"

        if hasConnectedDesktopModel {
            if usesDesktopPeer {
                var parts = ["Connected to \(targetName)"]
                if let model = modelName.flatMap({ trimmed($0) }) {
                    parts.append(model)
                }
                if let route = routeLabel.flatMap({ trimmed($0) }) {
                    parts.append("via \(route)")
                }
                return AssistantDesktopIndicator(
                    status: .connectedToMac,
                    symbolName: "desktopcomputer",
                    accessibilityLabel: "AI connection",
                    accessibilityValue: parts.joined(separator: ", ")
                )
            }
            return AssistantDesktopIndicator(
                status: .onDeviceMacReady,
                symbolName: deviceSymbol(for: deviceName),
                accessibilityLabel: "AI connection",
                accessibilityValue: "On this \(deviceName), \(targetName) ready"
            )
        }

        if isChecking {
            return AssistantDesktopIndicator(
                status: .checkingMac,
                symbolName: "desktopcomputer",
                accessibilityLabel: "AI connection",
                accessibilityValue: "Checking \(targetName) connection"
            )
        }

        return AssistantDesktopIndicator(
            status: .macUnavailable,
            symbolName: "desktopcomputer.trianglebadge.exclamationmark",
            accessibilityLabel: "AI connection",
            accessibilityValue: "\(targetName) unavailable, on this \(deviceName)"
        )
    }

    private static func deviceSymbol(for deviceName: String) -> String {
        deviceName.caseInsensitiveCompare("iPad") == .orderedSame ? "ipad" : "iphone"
    }

    private static func trimmed(_ value: String) -> String? {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
