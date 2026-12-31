import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()
    static var window: Duration = .seconds(6)

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let canUndo: Bool
        var actionTitle = "Undo"
        var hostID: UUID? = nil

        func isVisible(in host: UUID?) -> Bool {
            hostID == nil || hostID == host
        }
    }

    final class Current: ObservableObject {
        @Published fileprivate(set) var toast: Toast?
    }
    let current = Current()
    var toast: Toast? {
        get { current.toast }
        set { if current.toast != newValue { current.toast = newValue } }
    }
    @Published private(set) var hiddenIDs: Set<String> = []
    private var undoHidden: Set<String> = []
    private var heldHidden: [String: Set<String>] = [:]

    private var undoAction: (() async -> String?)?
    private var pendingCommit: (() async -> Void)?
    private var expiry: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let announce: @MainActor (String) -> Void

    init(announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }) {
        self.announce = announce
        #if os(iOS)
        let name = UIApplication.didEnterBackgroundNotification
        #else
        let name = NSApplication.willResignActiveNotification
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in await ToastCenter.shared.commitPending() }
        })
    }

    func deferRemoval(id: String, message: String,
                      failure: @escaping (String) -> String,
                      commit: @escaping () async -> String?) async {
        let previous = takePending()
        undoHidden.insert(id)
        publishHidden()
        pendingCommit = { [weak self] in
            let error = await commit()
            guard let self else { return }
            self.undoHidden.remove(id)
            self.publishHidden()
            if let error { self.show(failure(error), undo: nil) }
        }
        show(message) { [weak self] in
            self?.undoHidden.remove(id)
            self?.publishHidden()
            return nil
        }
        await previous?()
    }

    func holdHidden(_ ids: Set<String>, for owner: String) {
        heldHidden[owner] = ids.isEmpty ? nil : ids
        publishHidden()
    }

    private func publishHidden() {
        let all = heldHidden.values.reduce(undoHidden) { $0.union($1) }
        if all != hiddenIDs { hiddenIDs = all }
    }

    func deferCommit(message: String, undo: @escaping () async -> Void, commit: @escaping () async -> Void) async {
        let previous = takePending()
        pendingCommit = commit
        show(message) {
            await undo()
            return nil
        }
        await previous?()
    }

    var hasPendingCommit: Bool { pendingCommit != nil }

    func offerUndo(_ message: String, hostID: UUID? = nil, undo: (() async -> String?)?) async {
        let previous = takePending()
        show(message, undo: undo, hostID: hostID)
        await previous?()
    }

    func present(_ message: String, actionTitle: String = "Undo", window: Duration? = nil,
                 action: (@MainActor () -> Void)? = nil) {
        let previous = takePending()
        show(message, undo: action.map { run in { run(); return nil } }, actionTitle: actionTitle,
             window: window)
        Task { await previous?() }
    }

    func notify(_ message: String) {
        let previous = takePending()
        show(message, undo: nil)
        Task { await previous?() }
    }

    func undo() {
        Task { await performUndo() }
    }

    func performUndo() async {
        guard let action = undoAction else { return }
        expiry?.cancel()
        undoAction = nil
        pendingCommit = nil
        toast = nil
        if let failure = await action() {
            show("Couldn\u{2019}t undo: \(failure)", undo: nil)
        }
    }

    func dismiss() {
        Task { await commitPending() }
    }

    func dismiss(ifMatching id: UUID) {
        guard toast?.id == id else { return }
        let previous = takePending()
        Task { await previous?() }
    }

    func commitPending() async {
        await takePending()?()
    }

    private func takePending() -> (() async -> Void)? {
        expiry?.cancel()
        expiry = nil
        undoAction = nil
        toast = nil
        let commit = pendingCommit
        pendingCommit = nil
        return commit
    }

    #if DEBUG
    func showPreview(_ message: String) {
        show(message) { nil }
        expiry?.cancel()
    }
    #endif

    func offerRetry(_ message: String, retry: @escaping () async -> Void) async {
        let previous = takePending()
        show(message, undo: {
            await retry()
            return nil
        }, actionTitle: "Retry")
        await previous?()
    }

    private func show(_ message: String, undo: (() async -> String?)?, actionTitle: String = "Undo",
                      window: Duration? = nil, hostID: UUID? = nil) {
        undoAction = undo
        toast = Toast(message: message, canUndo: undo != nil, actionTitle: actionTitle, hostID: hostID)
        announce(message)
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: window ?? Self.window)
            guard !Task.isCancelled, let self else { return }
            self.expiry = nil
            await self.commitPending()
        }
    }
}

extension ToastCenter {
    func offerMoveUndo(title: String, to newStart: Date, span: CalendarEditSpan,
                       moveBack: @escaping () async -> String?) async {
        let when = newStart.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        await offerUndo("Moved \u{201C}\(title)\u{201D} to \(when)", undo: span == .thisEvent ? moveBack : nil)
    }
}

extension EnvironmentValues {
    @Entry var toastBottomInset: CGFloat = 0
    @Entry var toastObscured = false
}

extension View {
    func toastHost(edge: VerticalEdge = .bottom, hostID: UUID? = nil) -> some View {
        overlay { ToastView(edge: edge, hostID: hostID) }
    }
}

struct ToastView: View {
    var edge: VerticalEdge = .bottom
    var hostID: UUID? = nil
    @ObservedObject private var current = ToastCenter.shared.current
    private var center: ToastCenter { .shared }
    @Environment(\.toastBottomInset) private var pageInset
    @Environment(\.toastObscured) private var obscured
    @Environment(\.isPresented) private var isPresented
    private var barInset: CGFloat { isPresented ? 0 : pageInset }

    var body: some View {
        ZStack {
            if !obscured, let toast = current.toast, toast.isVisible(in: hostID) {
                #if os(macOS)
                macToast(toast)
                #else
                iosToast(toast)
                #endif
            }
        }
        .animation(.snappy(duration: 0.22), value: current.toast)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .top ? .top : .bottom)
    }

    #if os(macOS)
    private func macToast(_ toast: ToastCenter.Toast) -> some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            if toast.canUndo {
                Button(toast.actionTitle) { center.undo() }
                    .buttonStyle(MacToastActionButtonStyle())
                    .accessibilityIdentifier(toast.actionTitle == "Undo" ? "toast.undo" : "toast.action")
            }
            Button { center.dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 20, style: .circular)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .circular)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.16), radius: 14, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toast")
        .padding(.top, edge == .top ? DS.Space.m : 0)
        .padding(.bottom, edge == .bottom ? (barInset > 0 ? barInset + DS.Space.s : 24) : 0)
        .padding(.horizontal, DS.Space.l)
        .transition(.move(edge: edge == .top ? .top : .bottom).combined(with: .opacity))
        .id(toast.id)
    }
    #endif

    private func iosToast(_ toast: ToastCenter.Toast) -> some View {
        HStack(spacing: DS.Space.m) {
            Text(toast.message)
                .font(.callout)
                .lineLimit(2)
            if toast.canUndo {
                Button(toast.actionTitle) { center.undo() }
                    .buttonStyle(.inline)
                    #if os(iOS)
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
                    .padding(.vertical, -DS.Space.m)
                    .keyboardShortcut("z", modifiers: .command)
                    #endif
                    .accessibilityIdentifier(toast.actionTitle == "Undo" ? "toast.undo" : "toast.action")
            }
            Button { center.dismiss() } label: {
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .iconButton()
            .padding(.vertical, -DS.Space.m)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.m)
        .background(.background, in: .capsule)
        .floatingCapsule()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toast")
        .padding(.top, edge == .top ? DS.Space.m : 0)
        .padding(.bottom, edge == .bottom ? (barInset > 0 ? barInset + DS.Space.s : 18) : 0)
        .padding(.horizontal, DS.Space.l)
        .transition(.move(edge: edge == .top ? .top : .bottom).combined(with: .opacity))
        .id(toast.id)
    }
}

#if os(macOS)
private struct MacToastActionButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let link = Color(nsColor: .linkColor)
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(link)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                link.opacity(configuration.isPressed ? 0.22 : (hovered ? 0.16 : 0.11)),
                in: Capsule()
            )
            .onHover { hovered = $0 }
    }
}
#endif
