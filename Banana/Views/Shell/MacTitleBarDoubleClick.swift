#if os(macOS)
import AppKit
import SwiftUI

enum TitleBarDoubleClickAction: Equatable {
    case zoom, minimize, nothing

    init(systemSetting: String?) {
        switch systemSetting {
        case "Minimize": self = .minimize
        case "None": self = .nothing
        default: self = .zoom
        }
    }

    @MainActor func perform(on window: NSWindow) {
        switch self {
        case .zoom: window.performZoom(nil)
        case .minimize: window.performMiniaturize(nil)
        case .nothing: break
        }
    }
}

struct MacTitleBarSpace: NSViewRepresentable {
    func makeNSView(context: Context) -> Space { Space() }
    func updateNSView(_ view: Space, context: Context) {}

    final class Space: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

@MainActor
final class MacTitleBarDoubleClick {
    static let shared = MacTitleBarDoubleClick()
    private var monitor: Any?
    private weak var pressed: NSWindow?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handles(event) == true ? nil : event
        }
    }

    private func handles(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseUp {
            guard let window = pressed else { return false }
            pressed = nil
            TitleBarDoubleClickAction(systemSetting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
                .perform(on: window)
            return true
        }
        pressed = nil
        guard event.clickCount == 2, let window = event.window,
              Self.isBlank(event.locationInWindow, in: window) else { return false }
        pressed = window
        return true
    }

    static func isBlank(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard let toolbar = window.toolbar, let content = window.contentView, let frame = content.superview,
              window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen),
              window.attachedSheet == nil, point.y >= window.contentLayoutRect.maxY,
              let hit = frame.hitTest(point) else { return false }
        if hit is MacTitleBarSpace.Space { return true }
        if hit.isDescendant(of: content) { return false }
        if sequence(first: hit, next: \.superview).contains(where: { $0 is NSControl }) { return false }
        return !toolbar.items.contains { item in item.view.map(hit.isDescendant(of:)) ?? false }
    }
}
#endif
