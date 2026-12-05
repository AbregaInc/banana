import SwiftUI

enum BananaGaze: String, CaseIterable {
    case center = "Center"
    case up = "Up"
    case upRight = "UpRight"
    case right = "Right"
    case downRight = "DownRight"
    case down = "Down"
    case downLeft = "DownLeft"
    case left = "Left"
    case upLeft = "UpLeft"

    var title: String {
        switch self {
        case .center: "Center (default)"
        case .up: "Up"
        case .right: "Right"
        case .down: "Down"
        case .left: "Left"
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

    static func pickerRows(in direction: LayoutDirection) -> [[Self]] {
        let rows: [[Self]] = [
            [.upLeft, .up, .upRight],
            [.left, .center, .right],
            [.downLeft, .down, .downRight],
        ]
        return direction == .leftToRight ? rows : rows.map { Array($0.reversed()) }
    }
}

enum BananaControlPlacement {
    case topLeading, top, topTrailing, leading, trailing, bottomLeading, bottom, bottomTrailing

    static func bottomEdge(controlX: CGFloat, contentBounds: CGRect?, in direction: LayoutDirection) -> Self {
        guard let contentBounds, contentBounds.width > 0 else { return .bottom }
        let offset = controlX - contentBounds.midX
        guard abs(offset) > contentBounds.width / 6 else { return .bottom }
        let onLeadingSide = direction == .leftToRight ? offset < 0 : offset > 0
        return onLeadingSide ? .bottomLeading : .bottomTrailing
    }

    func inwardGaze(in direction: LayoutDirection) -> BananaGaze {
        let mirrored = direction == .rightToLeft
        switch self {
        case .topLeading: return mirrored ? .downLeft : .downRight
        case .top: return .down
        case .topTrailing: return mirrored ? .downRight : .downLeft
        case .leading: return mirrored ? .left : .right
        case .trailing: return mirrored ? .right : .left
        case .bottomLeading: return mirrored ? .upLeft : .upRight
        case .bottom: return .up
        case .bottomTrailing: return mirrored ? .upRight : .upLeft
        }
    }
}

struct BananaAIIcon: View {
    let placement: BananaControlPlacement
    var size: CGFloat = 22
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        BananaIconTile(image: Image("BananaGaze\(placement.inwardGaze(in: direction).rawValue)"), size: size)
            .opacity(enabled ? 1 : 0.45)
    }
}

struct BananaIconTile: View {
    let image: Image
    let size: CGFloat

    static func shape(for size: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
    }

    var body: some View {
        image
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(Self.shape(for: size))
            .accessibilityHidden(true)
    }
}
