import SwiftUI

enum LayoutClass: Int, Comparable, Sendable {
    case compact
    case regular

    static let regularWidth: CGFloat = 600

    init(width: CGFloat) {
        self = width >= Self.regularWidth ? .regular : .compact
    }

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    static let readableWidth: CGFloat = 720

    static func readableMargin(width: CGFloat, readable: CGFloat = readableWidth) -> CGFloat {
        max(0, ((width - readable) / 2).rounded(.down))
    }

    static let besideWidth: CGFloat = 1050

    static func opensBeside(width: CGFloat) -> Bool { width >= besideWidth }
}

extension EnvironmentValues {
    @Entry var layoutClass: LayoutClass = .compact
}

extension View {
    func measuresLayoutClass() -> some View {
        modifier(LayoutClassReader())
    }

    func readableColumn(_ readable: CGFloat = LayoutClass.readableWidth) -> some View {
        modifier(ReadableColumn(readable: readable))
    }
}

private struct ReadableColumn: ViewModifier {
    let readable: CGFloat
    @State private var margin: CGFloat = 0

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .frame(maxWidth: readable)
            .frame(maxWidth: .infinity)
        #else
        content
            .contentMargins(.horizontal, margin > DS.Space.l ? margin : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) {
                LayoutClass.readableMargin(width: $0.size.width, readable: readable)
            } action: { margin = $0 }
        #endif
    }
}

private struct LayoutClassReader: ViewModifier {
    @State private var layoutClass: LayoutClass = .compact

    func body(content: Content) -> some View {
        content
            .environment(\.layoutClass, layoutClass)
            .onGeometryChange(for: LayoutClass.self) { LayoutClass(width: $0.size.width) } action: {
                layoutClass = $0
            }
    }
}

struct WorkspaceColumns<Content: View, Detail: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var detail: Detail

    var body: some View {
        #if os(macOS)
        HSplitView {
            content.frame(minWidth: 220, idealWidth: 260, maxWidth: 300, maxHeight: .infinity)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        NavigationSplitView {
            content
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        #endif
    }
}
