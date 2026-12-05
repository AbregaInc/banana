#if STRESS_DEVICE_AUDIT && os(iOS) && !BANANA_PUBLIC
import UIKit
import os

/// Matches the physical XCTest recording to UIKit's touch clock in the isolated app.
/// The colored squares stop changing before the measured input.
@MainActor
final class StressPresentationClock: UIView {
    enum Surface: String {
        case mail, calendar
        var requested: Bool {
            ProcessInfo.processInfo.arguments.contains("--stress-" + rawValue + "-presentation-clock")
        }
    }
    fileprivate var surface: Surface = .mail
    private var observer: StressPresentationTouch?
    fileprivate var contact: [[Double]] = []
    fileprivate var capturesReminderTaps = false
    fileprivate var finishedTaps: [[[Double]]] = []
    private static weak var installed: StressPresentationClock?
    private let squares = (0..<5).map { _ in CALayer() }
    private var pulses: [[Double]] = []
    private var link: CADisplayLink?
    fileprivate var down: TimeInterval?
    fileprivate var up: TimeInterval?
    private var selected: TimeInterval?
    private var bodyPublished: TimeInterval?
    private var readerAppeared: TimeInterval?
    private var visibleBlockCount: Int?
    private var fullBodyPublished: TimeInterval?
    private var afterCommit: TimeInterval?
    private var updateLink: UIUpdateLink?


    static func attach(to list: UICollectionView, surface: Surface) {
        guard surface.requested, let window = list.window else { return }
        // The reminder checkbox sits above the collection. Observe its real contact
        // in the same window and on the same UIKit clock as the recorded grid.
        let measuresReminder = surface == .calendar
            && ProcessInfo.processInfo.arguments.contains("--stress-calendar-manual-tick")
        let touchView: UIView = measuresReminder ? window : list
        if let probe = installed, probe.window === window, probe.surface == surface {
            if let touch = probe.observer, touch.view !== touchView { touchView.addGestureRecognizer(touch) }
            return
        }
        let probe = StressPresentationClock(frame: .zero)
        probe.surface = surface
        probe.capturesReminderTaps = measuresReminder
        probe.isUserInteractionEnabled = false
        if surface == .mail, MailDiskReaderFixture.holdsTail {
            probe.isUserInteractionEnabled = true
            probe.accessibilityTraits = .button
            probe.addGestureRecognizer(UITapGestureRecognizer(target: probe, action: #selector(probe.releaseTail)))
        }
        probe.isAccessibilityElement = true
        probe.accessibilityIdentifier = "stress." + surface.rawValue + ".presentationClock"
        probe.accessibilityLabel = "Presentation clock"
        probe.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(probe)
        NSLayoutConstraint.activate([
            probe.trailingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            probe.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            probe.widthAnchor.constraint(equalToConstant: 40), probe.heightAnchor.constraint(equalToConstant: 8)
        ])
        for (index, square) in probe.squares.enumerated() {
            square.frame = CGRect(x: index * 8, y: 0, width: 8, height: 8)
            probe.layer.addSublayer(square)
        }
        let touch = StressPresentationTouch(target: nil, action: nil)
        probe.observer = touch
        touch.probe = probe
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        touchView.addGestureRecognizer(touch)
        installed = probe
        let link = CADisplayLink(target: probe, selector: #selector(probe.pulse(_:)))
        probe.link = link
        link.add(to: .main, forMode: .common)
    }

    static func recordSelection() {
        guard let probe = installed, probe.surface == .mail, probe.selected == nil else { return }
        probe.selected = CACurrentMediaTime()
    }

    @objc private func releaseTail() { MailDiskReaderFixture.releaseTail() }

    static func recordMailPublication(_ messages: Dictionary<MailMessageID, MailBody>.Keys, complete: Bool) {
        guard let probe = installed, probe.surface == .mail, probe.selected != nil,
              let message = MailDiskReaderFixture.measuredMessage, messages.contains(message) else { return }
        let now = CACurrentMediaTime()
        if probe.bodyPublished == nil { probe.bodyPublished = now }
        if complete, probe.fullBodyPublished == nil { probe.fullBodyPublished = now }
    }

    static func recordReaderBlockCount(_ text: MailText) {
        guard MailDiskReaderFixture.holdsTail, let probe = installed, probe.bodyPublished != nil,
              let opening = text.blocks.first, opening == MailDiskReaderFixture.openingBlock else { return }
        probe.visibleBlockCount = text.blocks.count
    }

    static func recordMailReaderAppearance(_ opening: MailTextBlock?) {
        guard let probe = installed, probe.surface == .mail, probe.bodyPublished != nil, probe.readerAppeared == nil,
              let opening, opening == MailDiskReaderFixture.openingBlock else { return }
        probe.readerAppeared = CACurrentMediaTime()
        // Passive observer. Keep the app's normal refresh rate and commit schedule.
        let observer = UIUpdateLink(view: probe)
        observer.addAction(to: .afterCATransactionCommit) { [weak probe] link, _ in
            probe?.afterCommit = CACurrentMediaTime()
            link.isEnabled = false
            probe?.updateLink = nil
        }
        probe.updateLink = observer
        observer.isEnabled = true
    }

    @objc private func pulse(_ link: CADisplayLink) {
        let target = link.targetTimestamp
        guard let window else { link.invalidate(); self.link = nil; return }
        guard !bounds.isEmpty, window.isKeyWindow else { return }
        if let previous = pulses.last, target - previous[1] < 0.16 {
            // A static screen can leave an entire 160 ms gap in the XCTest movie.
            // Vary the brightness of the magenta marker between codes so there is
            // a recorded frame just before the next transition. The eighth code
            // still stops the clock before the row can be tapped.
            if surface == .mail {
                let level = CGFloat(1 - 0.45 * max(0, target - previous[1]) / 0.16)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                squares[0].backgroundColor = UIColor(red: level, green: 0, blue: level, alpha: 1).cgColor
                CATransaction.commit()
            }
            return
        }
        let code = pulses.count
        let colors: [UIColor] = [.magenta] + (0..<3).map { (code & (1 << $0)) == 0 ? .black : .white } + [.cyan]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (square, color) in zip(squares, colors) { square.backgroundColor = color.cgColor }
        CATransaction.commit()
        pulses.append([Double(code), target, CACurrentMediaTime()])
        if pulses.count == 8 { link.invalidate(); self.link = nil }
    }

    override var accessibilityValue: String? {
        get {
            guard let window else { return nil }
            let rect = convert(bounds, to: window)
            var value: [String: Any] = ["pulses": pulses, "ready": pulses.count == 8,
                                        "rect": [rect.minX, rect.minY, rect.width, rect.height],
                                        "window": [window.bounds.width, window.bounds.height]]
            value["down"] = down
            value["up"] = up
            value["selected"] = selected
            if surface == .mail {
                value["diskReads"] = MailDiskReaderFixture.reads
                value["bodyPublished"] = bodyPublished
                value["fullBodyPublished"] = fullBodyPublished
                if MailDiskReaderFixture.holdsTail {
                    value["tailHeld"] = MailDiskReaderFixture.tailHeld
                    value["visibleBlockCount"] = visibleBlockCount
                }
                value["readerAppeared"] = readerAppeared
                value["firstObservedCommitAfterAppearance"] = afterCommit
            }
            else { value["contact"] = contact }
            if capturesReminderTaps { value["taps"] = finishedTaps }
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set { super.accessibilityValue = newValue }
    }
}

private final class StressPresentationTouch: UIGestureRecognizer {
    weak var probe: StressPresentationClock?
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    private func sample(_ touch: UITouch, in probe: StressPresentationClock) {
        let point = touch.location(in: nil)
        probe.contact.append([touch.timestamp, point.x, point.y, CACurrentMediaTime()])
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let probe, let touch = touches.first else { return }
        if probe.surface == .calendar {
            probe.contact.removeAll(keepingCapacity: true)
            probe.down = touch.timestamp
            probe.up = nil
            sample(touch, in: probe)
        } else if probe.down == nil { probe.down = touch.timestamp }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let probe, probe.surface == .calendar, let touch = touches.first else { return }
        sample(touch, in: probe)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let probe, let touch = touches.first {
            if probe.surface == .calendar { sample(touch, in: probe) }
            if probe.up == nil { probe.up = touch.timestamp }
            if probe.capturesReminderTaps, probe.finishedTaps.count < 4 {
                probe.finishedTaps.append(probe.contact)
            }
        }
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }
}

/// The synthetic inbox and row run the normal UI. This opt-in fixture serves the selected
/// message through the same compressed SQLite representation as a downloaded conversation.
@MainActor
enum MailDiskReaderFixture {
    fileprivate static let holdsTail = ProcessInfo.processInfo.arguments.contains("--stress-mail-hold-tail")
    private static var tailGate: (id: UUID, continuation: CheckedContinuation<Void, Never>)?
    fileprivate static var tailHeld: Bool { tailGate != nil }
    fileprivate static func releaseTail(_ id: UUID? = nil) {
        guard let gate = tailGate, id == nil || id == gate.id else { return }
        tailGate = nil
        gate.continuation.resume()
    }

    private(set) static var measuredMessage: MailMessageID?
    private(set) static var openingBlock: MailTextBlock?
    private(set) static var reads: [[String: Double]] = []

    /// Time a real reader command and its disk work when hardware touch automation is unavailable.
    /// The paired host independently checks the displayed paragraphs.
    static func measureOpen(in session: MailSession, directory: URL) async {
        guard let run = ProcessInfo.processInfo.environment["STRESS_MAIL_RUN"].flatMap(UUID.init(uuidString:)) else { return }
        if ProcessInfo.processInfo.arguments.contains("--stress-mail-await-trace") {
            let prefix = directory.appendingPathComponent("mail-command-" + run.uuidString)
            let start = prefix.appendingPathExtension("start")
            let ready = prefix.appendingPathExtension("ready")
            do {
                try Data(run.uuidString.utf8).write(to: ready, options: .atomic)
                defer { try? FileManager.default.removeItem(at: ready) }
                // The host can verify a different open conversation, return to the
                // inbox, then start the same cold read from a previously used reader.
                let back = prefix.appendingPathExtension("back")
                let token = Data(run.uuidString.utf8)
                defer { try? FileManager.default.removeItem(at: back) }
                let deadline = ContinuousClock.now + .seconds(90)
                while (try? Data(contentsOf: start)) != token {
                    if session.navigation.reader != nil, (try? Data(contentsOf: back)) == token {
                        try FileManager.default.removeItem(at: back)
                        session.close()
                    }
                    guard ContinuousClock.now < deadline else { return }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try FileManager.default.removeItem(at: start)
            } catch { return }
        }
        let began = CACurrentMediaTime()
        session.open(MailConversationID(account: MailFixtureConversations.account, thread: "long-reader"))
        let returned = CACurrentMediaTime()
        while reads.isEmpty, CACurrentMediaTime() - began < 15 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let report: [String: Any] = ["commandBegan": began, "commandReturned": returned, "diskReads": reads]
        let url = directory.appendingPathComponent("mail-command-" + run.uuidString + ".json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func install(in source: MailFixtureSource, root: URL) async throws {
        let id = MailMessageID(account: MailFixtureConversations.account, message: MailLongReaderFixture.messageID)
        precondition(source.bodies[id] != nil)
        let originalOnly = ProcessInfo.processInfo.arguments.contains("--stress-mail-original-only")
        let profileRead = ProcessInfo.processInfo.arguments.contains("--stress-mail-trace-read")
        let (stores, snippet) = try await Task.detached(priority: .userInitiated) {
            let stores = try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations())
            let (message, extraction) = MailLongReaderFixture.message(html: MailLongReaderFixture.html)
            let blobs = MailBlobStore(stores: stores)
            try await blobs.put(message, account: id.account, extraction: extraction, ftsRowID: 1, at: 1)
            if !originalOnly {
                let prepared = try await blobs.prepare(account: id.account, messageID: id.message, at: 2)
                precondition(prepared?.text.blocks.count == MailLongReaderFixture.paragraphs)
            }
            return (try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()), message.snippet ?? "")
        }.value
        // The inbox preview and loading card must not contain the sentence that
        // the recording uses to verify the actual disk-backed paragraph.
        let threadID = MailConversationID(account: id.account, thread: MailLongReaderFixture.threadID)
        guard var thread = source.threads[threadID],
              let index = thread.conversation.messages.firstIndex(where: { $0.id == id }) else {
            preconditionFailure("Missing synthetic inbox row")
        }
        thread.row.snippet = snippet
        thread.conversation.messages[index].firstLine = snippet
        thread.conversation.messages[index].body = originalOnly ? .preparing : .text
        source.threads[threadID] = thread
        source.bodies.removeValue(forKey: id)
        measuredMessage = id
        openingBlock = nil
        reads.removeAll()
        source.diskFixtureBody = { wanted, onOpening in
            guard wanted == id else { return nil }
            let began = CACurrentMediaTime()
            let storeReturn = OSAllocatedUnfairLock(initialState: Double?.none)
            let blobs = MailBlobStore(stores: stores)
            do {
                var openingReady: Double?
                var openingBlocks: Double?
                let forward: MailBodyOpening = { opening in
                    if case .text(let text, _, _) = opening {
                        openingReady = CACurrentMediaTime()
                        openingBlocks = Double(text.blocks.count)
                        openingBlock = text.blocks.first
                    }
                    await onOpening?(opening)
                }
                guard let read = try await blobs.forDisplay(account: id.account, messageID: id.message, at: 3,
                                                            onOpening: onOpening == nil ? nil : forward,
                                                            onStoreReturn: {
                    let time = CACurrentMediaTime()
                    if profileRead { os_signpost(.event, log: Signpost.log, name: "MailStoreReturned") }
                    storeReturn.withLock { $0 = time }
                })
                else { preconditionFailure("Missing synthetic disk body") }
                let value = read.value, hit = read.hit
                let ended = CACurrentMediaTime()
                if profileRead { os_signpost(.event, log: Signpost.log, name: "MailReaderResumed") }
                openingBlock = value.text.blocks.first
                var timing = ["began": began, "ended": ended, "preparedHit": hit ? 1.0 : 0.0,
                              "blocks": Double(value.text.blocks.count)]
                timing["storeReturned"] = storeReturn.withLock { $0 }
                timing["openingReady"] = openingReady
                timing["openingBlocks"] = openingBlocks
                reads.append(timing)
                if holdsTail, openingReady != nil, !Task.isCancelled {
                    let gateID = UUID()
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { gate in
                            if Task.isCancelled || tailGate != nil { gate.resume() }
                            else { tailGate = (gateID, gate) }
                        }
                    } onCancel: { Task { @MainActor in releaseTail(gateID) } }
                }
                return value.body
            } catch { preconditionFailure("Could not read synthetic disk body: \(error)") }
        }
        source.publish()
    }
}
#endif
