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

    func blankNowForTesting() {
        blankTask?.cancel()
        blankTask = nil
        rendersContent = false
    }
}
