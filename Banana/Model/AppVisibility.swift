import SwiftUI

@MainActor
final class AppVisibility: ObservableObject {
    static let shared = AppVisibility()

    @Published private(set) var isActive = true

    @Published private(set) var rendersContent = true

    static var snapshotGrace: TimeInterval = 2.5

    private var blankTask: Task<Void, Never>?

    func set(active: Bool) {
        if active {
            blankTask?.cancel()
            blankTask = nil
            if !rendersContent { rendersContent = true }
            if !isActive { isActive = true }
            return
        }

        guard isActive else { return }
        isActive = false
        blankTask?.cancel()
        blankTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.snapshotGrace))
            guard !Task.isCancelled else { return }
            self?.rendersContent = false
            self?.blankTask = nil
        }
    }

    #if os(iOS)
    private var foregroundObservers: [NSObjectProtocol] = []

    @discardableResult
    func noteLaunch(notifications: NotificationCenter = .default, settle: Duration = .seconds(5),
                    state: @escaping @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState },
                    inBackground: @escaping @MainActor () -> Void = {}) -> Task<Void, Never> {
        foregroundObservers.forEach(notifications.removeObserver)
        foregroundObservers = [UIScene.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification].map {
            notifications.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(active: true) }
            }
        }
        return Task { @MainActor [weak self] in
            try? await Task.sleep(for: settle)
            guard let self, state() == .background, isActive else { return }
            set(active: false)
            inBackground()
        }
    }
    #endif

    func blankNowForTesting() {
        blankTask?.cancel()
        blankTask = nil
        rendersContent = false
    }
}
