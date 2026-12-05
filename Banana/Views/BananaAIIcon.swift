import SwiftUI

enum BananaGaze: String, CaseIterable {
    case center = "Center"
    case upLeft = "UpLeft"
    case upRight = "UpRight"
    case downLeft = "DownLeft"
    case downRight = "DownRight"

    var title: String {
        switch self {
        case .center: "Center (default)"
        case .upLeft: "Up left"
        case .upRight: "Up right"
        case .downLeft: "Down left"
        case .downRight: "Down right"
        }
    }

    var choiceImageName: String { "IconChoice\(rawValue)" }
    var alternateIconName: String? { self == .center ? nil : "AppIcon\(rawValue)" }

    static func installed(named name: String?) -> Self? {
        allCases.first { $0.alternateIconName == name }
    }
}

enum BananaControlCorner {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    static func bottomEdge(controlX: CGFloat, contentX: CGFloat, in direction: LayoutDirection) -> Self {
        let onLeadingSide = direction == .leftToRight ? controlX <= contentX : controlX >= contentX
        return onLeadingSide ? .bottomLeading : .bottomTrailing
    }

    func inwardGaze(in direction: LayoutDirection) -> BananaGaze {
        let mirrored = direction == .rightToLeft
        switch self {
        case .topLeading: return mirrored ? .downLeft : .downRight
        case .topTrailing: return mirrored ? .downRight : .downLeft
        case .bottomLeading: return mirrored ? .upLeft : .upRight
        case .bottomTrailing: return mirrored ? .upRight : .upLeft
        }
    }
}

struct BananaAIIcon: View {
    let corner: BananaControlCorner
    var size: CGFloat = 22
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image("BananaGaze\(corner.inwardGaze(in: direction).rawValue)")
            .renderingMode(.original)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .opacity(enabled ? 1 : 0.45)
            .accessibilityHidden(true)
    }
}
