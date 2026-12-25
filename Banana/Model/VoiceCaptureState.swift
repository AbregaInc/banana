#if BANANA_MODULE_NOTES
import Foundation

enum VoiceCaptureFailure: Equatable, Sendable {
    case permissionDenied
    case microphoneBusy
    case recorderStartFailed

    var title: String {
        switch self {
        case .permissionDenied:
            "Microphone off"
        case .microphoneBusy:
            "The microphone is in use."
        case .recorderStartFailed:
            "Couldn’t record audio."
        }
    }

    var message: String? {
        switch self {
        case .permissionDenied:
            #if os(macOS)
            "Allow microphone access in System Settings."
            #else
            "Allow microphone access in Settings."
            #endif
        case .microphoneBusy, .recorderStartFailed:
            nil
        }
    }

    var showsSettingsAction: Bool {
        self == .permissionDenied
    }

    var showsRetryAction: Bool {
        self != .permissionDenied
    }

    var diagnosticReason: String {
        switch self {
        case .permissionDenied:
            "microphone_permission_denied"
        case .microphoneBusy:
            "microphone_in_use"
        case .recorderStartFailed:
            "recorder_start_failed"
        }
    }
}

struct VoiceCaptureRequest: Equatable, Sendable {
    let kind: VoiceNote.Kind
    let context: VoiceNote.Context?
}

enum VoiceCaptureState: Equatable, Sendable {
    case idle
    case recording(VoiceNote.Kind)
    case failed(VoiceCaptureFailure, VoiceCaptureRequest)

    var isPresented: Bool {
        self != .idle
    }

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var capturingKind: VoiceNote.Kind? {
        if case .recording(let kind) = self { return kind }
        return nil
    }

    var failure: VoiceCaptureFailure? {
        if case .failed(let reason, _) = self { return reason }
        return nil
    }

    var failedRequest: VoiceCaptureRequest? {
        if case .failed(_, let request) = self { return request }
        return nil
    }

    var blocksInteractiveDismissal: Bool {
        isRecording
    }
}

enum VoiceMicrophonePermission: Equatable, Sendable {
    case granted
    case undetermined
    case denied
}

struct VoiceCaptureLifecycle {
    enum StartDecision: Equatable {
        case alreadyRecording
        case requestPermission(VoiceCaptureRequest)
        case started(String)
        case failed(VoiceCaptureFailure, VoiceCaptureRequest)
    }

    enum DiagnosticOutcome: Equatable, Sendable {
        case failed(String)
        case cancelled(String)
    }

    enum ResumeReason: Equatable, Sendable {
        case aborted
        case cancelled
    }

    struct Hooks {
        var permission: () -> VoiceMicrophonePermission
        var isMicrophoneBusy: () -> Bool
        var pausePlayback: () -> Bool
        var resumePlayback: (ResumeReason) -> Void
        var startRecorder: (VoiceCaptureRequest) -> String?
        var discardRecorder: () -> Void
        var deleteAudioFile: (String) -> Void
        var cancelPendingExcerpt: () -> Void
        var notifyWatchStart: () -> Void
        var notifyWatchStop: () -> Void
        var recordDiagnostic: (DiagnosticOutcome) -> Void
    }

    private(set) var state: VoiceCaptureState = .idle
    private(set) var activeFilename: String?
    private(set) var resumeAfter = false

    @discardableResult
    mutating func begin(request: VoiceCaptureRequest, hooks: Hooks) -> StartDecision {
        guard !state.isRecording else {
            return .alreadyRecording
        }

        switch hooks.permission() {
        case .denied:
            state = .failed(.permissionDenied, request)
            hooks.recordDiagnostic(.failed(VoiceCaptureFailure.permissionDenied.diagnosticReason))
            return .failed(.permissionDenied, request)
        case .undetermined:
            state = .idle
            return .requestPermission(request)
        case .granted:
            break
        }

        if hooks.isMicrophoneBusy() {
            state = .failed(.microphoneBusy, request)
            hooks.recordDiagnostic(.failed(VoiceCaptureFailure.microphoneBusy.diagnosticReason))
            return .failed(.microphoneBusy, request)
        }

        resumeAfter = hooks.pausePlayback()

        guard let filename = hooks.startRecorder(request) else {
            let shouldResume = resumeAfter
            resumeAfter = false
            hooks.cancelPendingExcerpt()
            if shouldResume {
                hooks.resumePlayback(.aborted)
            }
            state = .failed(.recorderStartFailed, request)
            hooks.recordDiagnostic(.failed(VoiceCaptureFailure.recorderStartFailed.diagnosticReason))
            return .failed(.recorderStartFailed, request)
        }

        activeFilename = filename
        state = .recording(request.kind)
        hooks.notifyWatchStart()
        return .started(filename)
    }

    @discardableResult
    mutating func resolvePermission(granted: Bool, request: VoiceCaptureRequest, hooks: Hooks) -> StartDecision {
        guard !state.isRecording else {
            return .alreadyRecording
        }
        guard granted else {
            state = .failed(.permissionDenied, request)
            hooks.recordDiagnostic(.failed(VoiceCaptureFailure.permissionDenied.diagnosticReason))
            return .failed(.permissionDenied, request)
        }
        var grantedHooks = hooks
        grantedHooks.permission = { .granted }
        return begin(request: request, hooks: grantedHooks)
    }

    @discardableResult
    mutating func cancel(hooks: Hooks) -> Bool {
        guard state.isRecording else {
            if state.failure != nil {
                dismissFailure()
            }
            return false
        }

        let filename = activeFilename
        let shouldResume = resumeAfter
        activeFilename = nil
        resumeAfter = false

        hooks.cancelPendingExcerpt()
        hooks.discardRecorder()
        if let filename {
            hooks.deleteAudioFile(filename)
        }
        state = .idle
        hooks.notifyWatchStop()
        if shouldResume {
            hooks.resumePlayback(.cancelled)
        }
        hooks.recordDiagnostic(.cancelled("capture_cancelled"))
        return true
    }

    @discardableResult
    mutating func retry(hooks: Hooks) -> StartDecision? {
        guard case .failed(_, let request) = state else {
            return nil
        }
        state = .idle
        return begin(request: request, hooks: hooks)
    }

    mutating func dismissFailure() {
        guard case .failed = state else { return }
        state = .idle
    }

    mutating func markResumeAfter() {
        resumeAfter = true
    }

    mutating func complete() {
        guard state.isRecording else { return }
        activeFilename = nil
        resumeAfter = false
        state = .idle
    }
}
#endif
