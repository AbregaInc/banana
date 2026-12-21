#if BANANA_FEATURE_VOICE
#if os(macOS) && BANANA_MODULE_NOTES
import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class MacMeetingMonitor: ObservableObject {
    static let shared = MacMeetingMonitor()
    static let enabledDefaultsKey = "meetingDetectionEnabled"

    @Published private(set) var activePrompt: MeetingDetection?
    @Published private(set) var autoStopCountdown: Int?

    private let audioCollector = AudioProcessAttributionCollector()
    private var promptMachine = MeetingPromptStateMachine()
    private var autoStopState = MeetingAutoStopState()
    private var clamshellWarningState = MeetingClamshellMicWarningState()
    private var pollTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?
    private weak var smart: SmartScheduleStore?
    private var panel: MeetingPromptPanel?

    func start(smart: SmartScheduleStore) {
        self.smart = smart
        if sleepObserver == nil {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.handleSleepOrLidStop() }
            }
        }
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { break }
                await self?.pollOnce()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        dismissPanel()
    }

    func recordDetectedMeeting() {
        guard let detection = activePrompt else { return }
        let matchingInfo = smart?.todayMeetings.first { $0.id == detection.calendarEventID }
        if let matchingInfo {
            VoiceNoteStore.shared.beginMeetingCapture(
                for: matchingInfo,
                origin: .detectedPrompt,
                sourceID: detection.sourceID
            )
        } else {
            VoiceNoteStore.shared.beginDetectedMeetingCapture(
                title: detection.meetingTitle ?? "\(detection.appName) call",
                eventID: detection.calendarEventID,
                attendees: detection.attendees,
                origin: .detectedPrompt,
                sourceID: detection.sourceID
            )
        }
        activePrompt = nil
        dismissPanelIfNeeded()
    }

    func dismissDetectedMeeting() {
        promptMachine.dismiss(at: Date())
        activePrompt = nil
        dismissPanelIfNeeded()
    }

    func keepRecordingAfterAutoStopPrompt() {
        countdownTask?.cancel()
        countdownTask = nil
        autoStopCountdown = nil
        autoStopState.reset()
        dismissPanelIfNeeded()
    }

    func stopRecordingFromAutoStopPrompt() {
        countdownTask?.cancel()
        countdownTask = nil
        autoStopCountdown = nil
        autoStopState.reset()
        VoiceNoteStore.shared.finishCapture()
        dismissPanelIfNeeded()
    }

    private func pollOnce() async {
        let enabled = UserDefaults.standard.object(forKey: Self.enabledDefaultsKey) as? Bool ?? true
        let store = VoiceNoteStore.shared
        let isRecordingMeeting = store.capturing == .meeting
        let now = Date()

        let signals = await collectSignals(now: now, meetings: smart?.todayMeetings ?? [])

        if isRecordingMeeting {
            let lidClosed = ClamshellInspector.isLidClosed() ?? false
            let hasExternal = ClamshellInspector.hasActiveExternalDisplay()
            if MeetingLidStopPolicy.shouldStop(lidClosed: lidClosed, hasActiveExternalDisplay: hasExternal) {
                handleSleepOrLidStop()
                return
            }
            if clamshellWarningState.update(lidClosed: lidClosed, effectiveInputIsBuiltIn: MacAudioDeviceManager.effectiveInputIsBuiltIn()) {
                ToastCenter.shared.notify("MacBook closed — choose an external mic if needed")
            }

            let sourceActive: Bool
            if let sourceID = store.recordingMeetingSourceID {
                sourceActive = signals.attributedInputProcesses.contains { $0.bundleID == sourceID && $0.isRunningInput }
            } else {
                sourceActive = !signals.attributedInputProcesses.isEmpty
            }
            let audioActive = store.recorder.level > 0.04
            switch autoStopState.evaluate(
                origin: store.recordingOrigin,
                callProcessActive: sourceActive,
                audioActive: audioActive,
                now: now
            ) {
            case .promptStop(let seconds):
                beginAutoStopCountdown(seconds: seconds)
            case .hidePrompt:
                keepRecordingAfterAutoStopPrompt()
            case .none:
                break
            }
        } else {
            autoStopState.reset()
            if autoStopCountdown != nil {
                countdownTask?.cancel()
                countdownTask = nil
                autoStopCountdown = nil
            }
        }

        let detection = enabled ? MeetingDetector.evaluate(signals) : nil
        switch promptMachine.evaluate(
            detection: detection,
            enabled: enabled,
            isRecording: store.isRecording,
            now: now
        ) {
        case .show(let shown):
            activePrompt = shown
            presentPanel()
        case .hide:
            activePrompt = nil
            dismissPanelIfNeeded()
        case .none:
            break
        }
    }

    private func handleSleepOrLidStop() {
        let store = VoiceNoteStore.shared
        guard store.isRecording else { return }
        store.finishCapture(interrupted: true)
        keepRecordingAfterAutoStopPrompt()
    }

    private func beginAutoStopCountdown(seconds: Int) {
        countdownTask?.cancel()
        autoStopCountdown = seconds
        presentPanel()
        countdownTask = Task { @MainActor [weak self] in
            var remaining = seconds
            while remaining > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                remaining -= 1
                self.autoStopCountdown = remaining
            }
            guard !Task.isCancelled, let self else { return }
            self.stopRecordingFromAutoStopPrompt()
        }
    }

    private func collectSignals(now: Date, meetings: [MeetingInfo]) async -> MeetingSignals {
        let calendar = Self.activeCalendarCandidate(in: meetings, at: now)
        let runningApps = NSWorkspace.shared.runningApplications.compactMap { app -> RunningAppInfo? in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return RunningAppInfo(bundleID: bundleID, appName: app.localizedName ?? bundleID, isActive: app.isActive)
        }
        let browserURL = Self.frontmostBrowserDocumentURL(from: NSWorkspace.shared.frontmostApplication)
        let collector = audioCollector
        let attributed = await Task.detached(priority: .utility) {
            collector.activeInputProcesses()
        }.value

        return MeetingSignals(
            attributedInputProcesses: attributed,
            runningApps: runningApps,
            activeBrowserURL: browserURL,
            calendarEvent: calendar,
            selfBundleID: Bundle.main.bundleIdentifier ?? ""
        )
    }

    private static func activeCalendarCandidate(in meetings: [MeetingInfo], at now: Date) -> CalendarMeetingCandidate? {
        let match = meetings.first { meeting in
            let windowStart = meeting.start.addingTimeInterval(-600)
            let windowEnd = (meeting.end ?? meeting.start.addingTimeInterval(3600)).addingTimeInterval(600)
            return now >= windowStart && now <= windowEnd
        }
        guard let match else { return nil }
        let names = match.attendees.compactMap {
            let trimmed = $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : $0.email
        }
        return CalendarMeetingCandidate(
            eventID: match.id,
            title: match.title,
            start: match.start,
            end: match.end ?? match.start.addingTimeInterval(3600),
            hasJoinURL: match.joinURL != nil,
            attendees: names
        )
    }

    private static func frontmostBrowserDocumentURL(from app: NSRunningApplication?) -> URL? {
        guard let app,
              let bundleID = app.bundleIdentifier,
              MeetingDetector.browserApps[bundleID] != nil,
              AXIsProcessTrusted() else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focusedWindowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
              let windowElement = focusedWindowRef else {
            return nil
        }
        var docRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement as! AXUIElement, kAXDocumentAttribute as CFString, &docRef) == .success,
              let raw = docRef as? String,
              let url = URL(string: raw),
              url.scheme?.hasPrefix("http") == true else {
            return nil
        }
        return url
    }

    private func presentPanel() {
        if panel == nil {
            let created = MeetingPromptPanel(monitor: self)
            panel = created
        }
        panel?.positionTopRight()
        panel?.orderFrontRegardless()
    }

    private func dismissPanelIfNeeded() {
        guard activePrompt == nil && autoStopCountdown == nil else { return }
        dismissPanel()
    }

    private func dismissPanel() {
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class MeetingPromptPanel: NSPanel {
    init(monitor: MacMeetingMonitor) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 64),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = NSHostingView(rootView: MeetingPromptCardView(monitor: monitor))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func positionTopRight() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let size = contentView?.fittingSize ?? NSSize(width: 320, height: 64)
        let origin = NSPoint(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 12)
        setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

private struct MeetingPromptCardView: View {
    @ObservedObject var monitor: MacMeetingMonitor

    var body: some View {
        Group {
            if let countdown = monitor.autoStopCountdown {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill")
                        .foregroundStyle(.red)
                    Text("Meeting ended \u{00B7} \(countdown)s")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    Spacer(minLength: 8)
                    Button("Keep") { monitor.keepRecordingAfterAutoStopPrompt() }
                        .buttonStyle(.borderless)
                    Button("Stop") { monitor.stopRecordingFromAutoStopPrompt() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            } else if let prompt = monitor.activePrompt {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle")
                        .foregroundStyle(Color.accentColor)
                    Text(prompt.meetingTitle ?? prompt.appName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Record") { monitor.recordDetectedMeeting() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button {
                        monitor.dismissDetectedMeeting()
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.separator.opacity(0.4), lineWidth: 1)
        }
    }
}
#endif
#endif
