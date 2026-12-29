import AppKit
import SwiftUI

final class RecordingWindow: NSWindow {
    var calls: [String] = []
    override func performZoom(_ sender: Any?) { calls.append("zoom") }
    override func performMiniaturize(_ sender: Any?) { calls.append("minimize") }
}

struct SampleShell: View {
    @State private var text = ""

    var body: some View {
        NavigationSplitView {
            List { Text("Calendar") }.navigationSplitViewColumnWidth(220).toolbar(removing: .sidebarToggle)
        } detail: {
            Color.white
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        HStack { Button("Today") {}; Menu("Dec") { Button("Jan") {} }.fixedSize() }
                            .frame(width: 294, height: 36, alignment: .leading)
                            .background { MacTitleBarSpace() }
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .principal) {
                        TextField("Search", text: $text).textFieldStyle(.plain).frame(width: 272, height: 36)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .primaryAction) {
                        Button("Info") {}.frame(width: 170, height: 36, alignment: .trailing)
                            .background { MacTitleBarSpace() }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                .toolbar(removing: .title)
        }
    }
}

@MainActor func check(_ value: Bool, _ message: String) {
    guard !value else { return }
    print("FAIL: \(message)")
    fflush(stdout)
    exit(1)
}

@MainActor func press(_ window: RecordingWindow, x: CGFloat, below top: CGFloat = 26, clicks: Int = 2) -> [String] {
    window.calls = []
    let point = NSPoint(x: x, y: window.frame.height - top)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: clicks, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0)!, atStart: false)
    }
    while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: Date().addingTimeInterval(0.05),
                                      inMode: .default, dequeue: true) {
        if !MacTitleBarDoubleClick.isBlank(point, in: window) { continue }
        NSApp.sendEvent(event)
    }
    return window.calls
}

@MainActor func verify(_ window: RecordingWindow) {
    check(TitleBarDoubleClickAction(systemSetting: nil) == .zoom, "no setting maximizes")
    check(TitleBarDoubleClickAction(systemSetting: "Maximize") == .zoom, "Zoom maximizes")
    check(TitleBarDoubleClickAction(systemSetting: "Fill") == .zoom, "Fill maximizes")
    check(TitleBarDoubleClickAction(systemSetting: "Minimize") == .minimize, "Minimize minimizes")
    check(TitleBarDoubleClickAction(systemSetting: "None") == .nothing, "Do Nothing does nothing")
    MacTitleBarDoubleClick.shared.install()
    let items = window.toolbar!.items.compactMap(\.view).map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
    check(items.count == 3, "the sample toolbar has its three items")
    let (leading, search, trailing) = (items[0], items[1], items[2])
    UserDefaults.standard.set("Maximize", forKey: "AppleActionOnDoubleClick")
    for (name, x) in [("above the sidebar", 110), ("beside the date", leading.maxX - 12),
                      ("between items", (search.maxX + trailing.minX) / 2), ("beside the buttons", trailing.minX + 12)] {
        check(press(window, x: x) == ["zoom"], "a double-click \(name) maximizes")
        check(press(window, x: x, clicks: 3).isEmpty, "a third click \(name) does not undo it")
    }
    for (name, x) in [("the first button", leading.minX + 14), ("the search field", search.midX), ("the last button", trailing.maxX - 14)] {
        check(!MacTitleBarDoubleClick.isBlank(NSPoint(x: x, y: window.frame.height - 26), in: window), "\(name) keeps its clicks")
    }
    for x in stride(from: CGFloat(16), through: 72, by: 1) {
        let hit = window.contentView!.superview!.hitTest(NSPoint(x: x, y: window.frame.height - 26))
        if hit is NSControl {
            check(!MacTitleBarDoubleClick.isBlank(NSPoint(x: x, y: window.frame.height - 26), in: window), "window buttons keep their clicks")
        }
    }
    check(!MacTitleBarDoubleClick.isBlank(NSPoint(x: 700, y: 300), in: window), "the page below keeps its clicks")
    UserDefaults.standard.set("Minimize", forKey: "AppleActionOnDoubleClick")
    check(press(window, x: 110) == ["minimize"], "the system's Minimize choice is honoured")
    UserDefaults.standard.set("None", forKey: "AppleActionOnDoubleClick")
    check(press(window, x: 110).isEmpty, "the system's Do Nothing choice is honoured")
    UserDefaults.standard.removeObject(forKey: "AppleActionOnDoubleClick")
    print("PASS: title bar double-click")
    fflush(stdout)
    exit(0)
}

@main struct TitleBarTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = RecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: SampleShell())
        host.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1120, height: 780))
        window.toolbarStyle = .unified
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { verify(window) }
        app.run()
    }
}
