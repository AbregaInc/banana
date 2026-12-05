import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
enum PlatformAppIcon {
    static var isSupported: Bool {
        #if os(iOS)
        UIApplication.shared.supportsAlternateIcons
        #else
        true
        #endif
    }

    static var current: BananaGaze? {
        #if os(iOS)
        BananaGaze.installed(named: UIApplication.shared.alternateIconName)
        #else
        UserDefaults.standard.string(forKey: dockKey).flatMap(BananaGaze.init(rawValue:)) ?? .center
        #endif
    }

    static func apply(_ gaze: BananaGaze) async throws {
        #if os(iOS)
        try await UIApplication.shared.setAlternateIconName(gaze.alternateIconName)
        #else
        try displayDockIcon(gaze)
        UserDefaults.standard.set(gaze == .center ? nil : gaze.rawValue, forKey: dockKey)
        #endif
    }

    #if os(macOS)
    private static let dockKey = "bananaDockGaze"

    static func restoreDockIcon() {
        guard let gaze = current, gaze != .center else { return }
        do {
            try displayDockIcon(gaze)
        } catch {
            UserDefaults.standard.removeObject(forKey: dockKey)
        }
    }

    private static func displayDockIcon(_ gaze: BananaGaze) throws {
        if gaze == .center {
            NSApp.applicationIconImage = nil
        } else {
            guard let image = NSImage(named: gaze.choiceImageName) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            NSApp.applicationIconImage = image
        }
    }
    #endif
}

@MainActor
final class AppIconSelection: ObservableObject {
    static let shared = AppIconSelection(current: { PlatformAppIcon.current }, apply: PlatformAppIcon.apply)

    @Published private(set) var selected: BananaGaze?
    @Published private(set) var pending: BananaGaze?
    @Published var errorMessage: String?

    private let current: () -> BananaGaze?
    private let apply: (BananaGaze) async throws -> Void

    init(current: @escaping () -> BananaGaze?, apply: @escaping (BananaGaze) async throws -> Void) {
        self.current = current
        self.apply = apply
        selected = current()
    }

    func refresh() {
        let installed = current()
        if selected != installed { selected = installed }
    }

    func choose(_ gaze: BananaGaze) async {
        guard pending == nil else { return }
        refresh()
        guard gaze != selected else { return }
        errorMessage = nil
        pending = gaze
        do {
            try await apply(gaze)
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
        pending = nil
    }
}
