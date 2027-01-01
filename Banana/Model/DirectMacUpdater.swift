#if os(macOS) && BANANA_DIRECT
import SwiftUI
import Sparkle

@MainActor
final class DirectMacUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = DirectMacUpdater()
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false
    @Published private(set) var automaticallyDownloadsUpdates = false
    private var controller: SPUStandardUpdaterController!
    private var started = false
    private var installStaged: (() -> Void)?
    private var waiting: Timer?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .assign(to: &$automaticallyChecksForUpdates)
        controller.updater.publisher(for: \.automaticallyDownloadsUpdates)
            .assign(to: &$automaticallyDownloadsUpdates)
    }

    func start() {
        guard !started else { return }
        started = true
        controller.startUpdater()
        if controller.updater.automaticallyChecksForUpdates {
            controller.updater.checkForUpdatesInBackground()
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.versionString
        MainActor.assumeIsolated {
            PlaybackDiagnostics.shared.log("⬆️ update", "\(version) downloaded, installing once the Mac is left alone")
            installStaged = immediateInstallHandler
            installWhenLeftAlone()
        }
        return true
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated {
            MacWindowRestorationController.shared.prepareForTermination()
            PlaybackDiagnostics.shared.log(
                "⬆️ update",
                "relaunching with \(MacWindowRestorationController.shared.captureSummary())"
            )
        }
    }

    private func installWhenLeftAlone() {
        waiting?.invalidate()
        guard let installStaged else { return }
        let sinceInput = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if MacUpdateMoment.installsNow(sinceInput: sinceInput, playing: Self.isPlaying) {
            MacWindowRestorationController.shared.prepareForTermination()
            PlaybackDiagnostics.shared.log(
                "⬆️ update",
                "installing and reopening (\(MacWindowRestorationController.shared.captureSummary()))"
            )
            installStaged()
            return
        }
        waiting = Timer.scheduledTimer(withTimeInterval: MacUpdateMoment.recheck, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.installWhenLeftAlone() }
        }
    }

    private static var isPlaying: Bool {
        #if BANANA_MODULE_PODCASTS
        WakeCoordinator.shared.player.isPlaying
        #else
        false
        #endif
    }

    func check() { controller.checkForUpdates(nil) }
    func setAutomaticChecks(_ enabled: Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
    }
    func setAutomaticDownloads(_ enabled: Bool) {
        controller.updater.automaticallyDownloadsUpdates = enabled
    }
}

struct DirectMacUpdateButton: View {
    @ObservedObject private var updater = DirectMacUpdater.shared
    var body: some View {
        Button("Check for Updates…") { updater.check() }
            .disabled(!updater.canCheckForUpdates)
    }
}
struct DirectMacUpdateSettings: View {
    @ObservedObject private var updater = DirectMacUpdater.shared
    var body: some View {
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updater.automaticallyChecksForUpdates },
                set: { updater.setAutomaticChecks($0) }))
            Toggle("Install updates automatically", isOn: Binding(
                get: { updater.automaticallyDownloadsUpdates },
                set: { updater.setAutomaticDownloads($0) }))
                .disabled(!updater.automaticallyChecksForUpdates)
            DirectMacUpdateButton()
        }
    }
}
#endif
