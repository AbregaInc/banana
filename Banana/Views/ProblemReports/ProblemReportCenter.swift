import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ProblemReportPageContext {
    enum Row: Equatable {
        case toggle(String, defaultOn: Bool)
        case fixed(String)
    }
    var row: Row
    var context: [String: ProblemReport.Value] = [:]
    var attachments: @Sendable () async -> [ProblemReport.Attachment] = { [] }
}

struct ProblemReportDraft: Identifiable {
    let id = UUID()
    var page: String
    var screenshot: PlatformImage?
    var pageContext: ProblemReportPageContext?
    var preparation = ProblemReportPreparation()
    var note = ""
    var includeScreenshot = true
    var includePage = true
    var replacingReportID: String? = nil
}

#if os(iOS)
typealias PlatformImage = UIImage
#else
typealias PlatformImage = NSImage
#endif

@MainActor
final class ProblemReportCenter: ObservableObject {
    static let shared = ProblemReportCenter()

    private var providers: [String: (owner: ObjectIdentifier?, make: () -> ProblemReportPageContext?)] = [:]

    private var foregroundPages: [(owner: UUID, page: AppSection)] = []

    func foreground(_ page: AppSection, owner: UUID) {
        leaveForeground(owner: owner)
        foregroundPages.append((owner, page))
    }

    func leaveForeground(owner: UUID) {
        foregroundPages.removeAll { $0.owner == owner }
    }

    func provide(_ page: AppSection, owner: ObjectIdentifier? = nil, _ provider: @escaping () -> ProblemReportPageContext?) {
        providers[page.rawValue] = (owner, provider)
    }

    func withdraw(_ page: AppSection, owner: ObjectIdentifier? = nil) {
        guard providers[page.rawValue]?.owner == owner else { return }
        providers[page.rawValue] = nil
    }

    static func reportedCalendarIDs(_ days: some Sequence<[Occurrence]>) -> [String] {
        var ids: [String] = []
        for day in days {
            ids.append(contentsOf: day.prefix(200 - ids.count).lazy.map(\.id))
            if ids.count == 200 { break }
        }
        return ids
    }

    func noteCalendar(start: Date?, end: Date?, occurrencesByDay: some Sequence<[Occurrence]>) {
        guard let start, let end else { return }
        let ids = Self.reportedCalendarIDs(occurrencesByDay)
        provide(.plan) {
            ProblemReportPageContext(row: .fixed("Days shown"), context: [
                "start": .text(start.ISO8601Format()), "end": .text(end.ISO8601Format()),
                "ids": .list(ids),
            ])
        }
    }

    #if os(iOS)
    private weak var presented: UIViewController?
    #else
    private var presented: NSWindow?
    #endif
    private var preparing: ProblemReportPreparation?

    func open(context: ProblemReportPageContext? = nil, page: AppSection? = nil) {
        openNow(context: context, page: page)
    }

    private func openNow(context: ProblemReportPageContext?, page: AppSection?) {
        guard presented == nil else { return }
        let name = page?.rawValue ?? foregroundPages.last?.page.rawValue ?? ProblemReporter.page
        let began = DispatchTime.now().uptimeNanoseconds
        let screenshot = Self.captureScreen()
        #if DEBUG
        if let screenshot, let jpeg = Self.jpeg(screenshot) {
            try? jpeg.write(to: FileManager.default.temporaryDirectory.appending(path: "report-capture.jpg"))
        }
        #endif
        let captured = DispatchTime.now().uptimeNanoseconds
        let pageContext = context ?? providers[name]?.make()
        let preparation = ProblemReportPreparation.start(
            screenshot: screenshot.map { image in { @Sendable in Self.attachment(image) } },
            log: { await ProblemReporter.scrubbedLog() },
            page: pageContext?.attachments)
        let prepared = DispatchTime.now().uptimeNanoseconds
        var draft = ProblemReportDraft(page: name, screenshot: screenshot, pageContext: pageContext, preparation: preparation)
        if case .toggle(_, let on)? = draft.pageContext?.row { draft.includePage = on }
        preparing = preparation
        present(draft)
        if presented == nil { abandon() }
        let done = DispatchTime.now().uptimeNanoseconds
        PlaybackDiagnostics.shared.log("📝 report opened",
            "page=\(name) screenshot=\(Self.milliseconds(captured - began))ms prepare=\(Self.milliseconds(prepared - captured))ms total=\(Self.milliseconds(done - began))ms leftOut=\(Self.leftOut)")
    }

    private static func milliseconds(_ nanoseconds: UInt64) -> String {
        String(format: "%.1f", Double(nanoseconds) / 1_000_000)
    }

    private func abandon() {
        preparing?.cancel()
        preparing = nil
    }

    func reopen(_ report: ProblemReport) {
        guard presented == nil else { return }
        let preparation = ProblemReportPreparation.start(
            screenshot: nil,
            log: { await ProblemReporter.scrubbedLog() },
            page: nil)
        let draft = ProblemReportDraft(page: report.page, screenshot: nil, pageContext: nil,
                                       preparation: preparation, note: report.note ?? "",
                                       includeScreenshot: false, includePage: false,
                                       replacingReportID: report.id)
        preparing = preparation
        present(draft)
        if presented == nil { abandon() }
    }

    @discardableResult
    func send(_ draft: ProblemReportDraft) -> Bool {
        let began = DispatchTime.now().uptimeNanoseconds
        var report = ProblemReport(kind: .problem, page: draft.page, note: draft.note)
        report.context = draft.pageContext?.context ?? [:]
        report.context["included"] = .flag(draft.includePage)
        let parts = draft.preparation.choosing(screenshot: draft.includeScreenshot, page: draft.includePage)
        preparing = nil
        let delivery = ProblemReporter.shared.send(report, preparing: parts)
        let saved = DispatchTime.now().uptimeNanoseconds
        if let delivery {
            dismiss()
            if let replacingID = draft.replacingReportID {
                Task { await ProblemReporter.shared.discard(id: replacingID) }
            }
            ToastCenter.shared.notify("Sending report…")
            let preparation = draft.preparation
            Task { @MainActor in
                let result = await delivery.value
                preparation.cancel()
                await self.present(delivery: result)
            }
        } else {
            preparing = draft.preparation
        }
        let done = DispatchTime.now().uptimeNanoseconds
        PlaybackDiagnostics.shared.log("📝 report send",
            "page=\(draft.page) saved=\(delivery != nil) save=\(Self.milliseconds(saved - began))ms total=\(Self.milliseconds(done - began))ms")
        return delivery != nil
    }

    func present(delivery result: ProblemReportOutbox.Delivery) async {
        switch result {
        case .sent, .queued:
            ToastCenter.shared.notify(result.toastMessage)
        case .refused(let id):
            await ToastCenter.shared.offerRetry(result.toastMessage) {
                await self.retryReport(id: id)
            }
        }
    }

    func retryReport(id: String) async {
        ToastCenter.shared.notify("Sending report…")
        guard let result = await ProblemReporter.shared.retry(id: id) else { return }
        await present(delivery: result)
    }

    func dismiss() {
        abandon()
        #if os(iOS)
        presented?.dismiss(animated: true)
        #else
        if let sheet = presented {
            if let parent = sheet.sheetParent { parent.endSheet(sheet) } else { sheet.close() }
        }
        #endif
        presented = nil
    }

    private func present(_ draft: ProblemReportDraft) {
        let sheet = ProblemReportSheet(draft: draft, send: { [weak self] in self?.send($0) ?? false },
                                       cancel: { [weak self] in self?.dismiss() })
        #if os(iOS)
        guard let top = Self.topController() else { return }
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        host.presentationController?.delegate = Coordinator.shared
        top.present(host, animated: true)
        presented = host
        #else
        let window = NSWindow(contentViewController: NSHostingController(rootView: sheet))
        window.title = "Report a Problem"
        presented = window
        if var parent = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) {
            while let attached = parent.attachedSheet { parent = attached }
            parent.beginSheet(window)
        } else {
            window.styleMask = [.titled, .closable]
            NSApp.activate()
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
        #endif
    }

    #if os(iOS)
    private final class Coordinator: NSObject, UIAdaptivePresentationControllerDelegate {
        static let shared = Coordinator()
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            MainActor.assumeIsolated {
                ProblemReportCenter.shared.presented = nil
                ProblemReportCenter.shared.abandon()
            }
        }
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return (active.isEmpty ? scenes : active).flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
    }

    private static func topController() -> UIViewController? {
        var top = keyWindow()?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    #endif

    #if os(iOS)
    static func isMenu(_ view: UIView) -> Bool { NSStringFromClass(type(of: view)).contains("ContextMenu") }
    #endif
    private(set) static var leftOut = 0

    static func captureScreen() -> PlatformImage? {
        #if os(iOS)
        guard let window = keyWindow() else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, window.traitCollection.displayScale)
        let menus = window.subviews.filter(isMenu)
        leftOut = menus.count
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            if menus.isEmpty {
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            } else {
                for view in window.subviews where !isMenu(view) && !view.isHidden {
                    view.drawHierarchy(in: view.frame, afterScreenUpdates: false)
                }
            }
        }
        #else
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
        #endif
    }

    nonisolated static func attachment(_ screenshot: PlatformImage) -> ProblemReport.Attachment? {
        jpeg(screenshot).map { ProblemReport.Attachment(name: .screenshot, type: "image/jpeg", data: $0) }
    }

    nonisolated static func jpeg(_ image: PlatformImage) -> Data? {
        #if os(iOS)
        return image.jpegData(compressionQuality: 0.6)
        #else
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
        #endif
    }
}

#if os(iOS)
extension Notification.Name {
    static let deviceDidShake = Notification.Name("deviceDidShake")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        guard motion == .motionShake else { return }
        NotificationCenter.default.post(name: .deviceDidShake, object: nil)
    }
}

private final class FirstResponderProbe: NSObject {
    nonisolated(unsafe) static weak var found: UIResponder?
}

extension UIResponder {
    @objc fileprivate func reportProbeFirstResponder(_ sender: Any?) { FirstResponderProbe.found = self }

    @MainActor static var isTyping: Bool {
        FirstResponderProbe.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.reportProbeFirstResponder(_:)), to: nil, from: nil, for: nil)
        return FirstResponderProbe.found is UITextInput
    }
}
#endif

struct ProblemReporting: ViewModifier {
    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
                guard !UIResponder.isTyping else { return }
                ProblemReportCenter.shared.open()
            }
            #endif
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.arguments.contains("--report-problem") else { return }
                try? await Task.sleep(for: .seconds(2))
                ProblemReportCenter.shared.open()
            }
            #endif
    }
}

private struct ProblemReportForeground: ViewModifier {
    let page: AppSection
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { ProblemReportCenter.shared.foreground(page, owner: owner) }
            .onDisappear { ProblemReportCenter.shared.leaveForeground(owner: owner) }
    }
}

extension View {
    func problemReportPage(_ page: AppSection) -> some View { modifier(ProblemReportForeground(page: page)) }
    func problemReporting() -> some View { modifier(ProblemReporting()) }
}

extension ProblemReportPageContext {
    static func conversation(_ reported: ReportedConversation) -> ProblemReportPageContext {
        ProblemReportPageContext(row: .fixed("Conversation details"), context: reported.context)
    }
}

struct ProvidesConversationReport: ViewModifier {
    let page: AppSection
    let reported: () -> ReportedConversation
    @State private var owner = Owner()

    final class Owner {}

    func body(content: Content) -> some View {
        content
            .onAppear {
                let reported = reported
                ProblemReportCenter.shared.provide(page, owner: ObjectIdentifier(owner)) { .conversation(reported()) }
            }
            .onDisappear { ProblemReportCenter.shared.withdraw(page, owner: ObjectIdentifier(owner)) }
    }
}

struct ReportProblemMenuItem: View {
    var body: some View {
        Button { ProblemReportCenter.shared.open() } label: {
            Label("Report a Problem", systemImage: "exclamationmark.bubble")
        }
        .accessibilityIdentifier("report.problem")
    }
}
