#if os(iOS)
import SwiftUI
import UIKit

struct AppSwitcherPreview: UIViewRepresentable {
    var rendersContent: Bool

    func makeUIView(context: Context) -> AppSwitcherPreviewView {
        AppSwitcherPreviewView()
    }

    func updateUIView(_ view: AppSwitcherPreviewView, context: Context) {
        view.setRendersContent(rendersContent)
    }
}

final class AppSwitcherPreviewView: UIView {
    private let snapshot: (UIWindow) -> UIView?
    private var frameView: UIView?
    private var rendersContent = true

    init(snapshot: @escaping (UIWindow) -> UIView? = { $0.snapshotView(afterScreenUpdates: false) }) {
        self.snapshot = snapshot
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidEnterBackground(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { discardFrame() }
    }

    func captureFrame(in window: UIWindow) {
        guard frameView?.superview == nil else { return }
        frameView = snapshot(window)
    }

    func showFrame(in window: UIWindow) {
        guard frameView?.superview == nil, let frame = frameView ?? snapshot(window) else { return }
        frameView = frame
        frame.frame = window.bounds
        frame.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        frame.isUserInteractionEnabled = false
        frame.accessibilityElementsHidden = true
        window.addSubview(frame)
    }

    func discardFrame() {
        frameView?.removeFromSuperview()
        frameView = nil
    }

    func setRendersContent(_ rendersContent: Bool) {
        self.rendersContent = rendersContent
        discardFrameWhenActive()
    }

    private func discardFrameWhenActive() {
        guard rendersContent, frameView != nil, window?.windowScene?.activationState == .foregroundActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.rendersContent, self.window?.windowScene?.activationState == .foregroundActive else { return }
            self.discardFrame()
        }
    }

    private func window(in notification: Notification) -> UIWindow? {
        guard let window, let scene = notification.object as? UIScene, window.windowScene === scene else { return nil }
        return window
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        if let window = window(in: notification) { captureFrame(in: window) }
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        if let window = window(in: notification) { showFrame(in: window) }
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        if window(in: notification) != nil { discardFrameWhenActive() }
    }
}
#endif
