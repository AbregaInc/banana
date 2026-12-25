#if BANANA_MODULE_NOTES
import XCTest

final class VoiceCaptureStateTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "voice-capture-state-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private final class RecorderSpy {
        var permission: VoiceMicrophonePermission = .granted
        var microphoneBusy = false
        var wasPlaying = false
        var startResults: [String?] = ["capture.m4a"]
        var startedRequests: [VoiceCaptureRequest] = []
        var pauseCount = 0
        var resumeReasons: [VoiceCaptureLifecycle.ResumeReason] = []
        var discardCount = 0
        var deletedFilenames: [String] = []
        var excerptCancelCount = 0
        var watchStartCount = 0
        var watchStopCount = 0
        var diagnostics: [VoiceCaptureLifecycle.DiagnosticOutcome] = []
        var persistedNotes: [VoiceNote] = []

        func makeHooks(directory: URL) -> VoiceCaptureLifecycle.Hooks {
            VoiceCaptureLifecycle.Hooks(
                permission: { self.permission },
                isMicrophoneBusy: { self.microphoneBusy },
                pausePlayback: {
                    self.pauseCount += 1
                    return self.wasPlaying
                },
                resumePlayback: { self.resumeReasons.append($0) },
                startRecorder: { request in
                    self.startedRequests.append(request)
                    let next = self.startResults.isEmpty ? nil : self.startResults.removeFirst()
                    if let next {
                        let url = directory.appending(path: next)
                        try? Data("audio".utf8).write(to: url)
                    }
                    return next
                },
                discardRecorder: { self.discardCount += 1 },
                deleteAudioFile: { filename in
                    self.deletedFilenames.append(filename)
                    try? FileManager.default.removeItem(at: directory.appending(path: filename))
                },
                cancelPendingExcerpt: { self.excerptCancelCount += 1 },
                notifyWatchStart: { self.watchStartCount += 1 },
                notifyWatchStop: { self.watchStopCount += 1 },
                recordDiagnostic: { self.diagnostics.append($0) }
            )
        }
    }

    func testCancelCaptureCleansUpAudioPlaybackWatchAndDiagnosticsWithoutSavingNote() {
        let spy = RecorderSpy()
        spy.wasPlaying = true
        spy.startResults = ["temp-note.m4a"]
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let context = VoiceNote.Context(episodeID: "ep-1", episodeTitle: "Episode 1", podcastTitle: "Show", timestamp: 42)
        let request = VoiceCaptureRequest(kind: .podcastCapture, context: context)

        let started = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(started, .started("temp-note.m4a"))
        XCTAssertEqual(lifecycle.state, .recording(.podcastCapture))
        XCTAssertTrue(lifecycle.state.isRecording)
        XCTAssertTrue(lifecycle.state.isPresented)
        XCTAssertTrue(lifecycle.state.blocksInteractiveDismissal)
        XCTAssertEqual(spy.watchStartCount, 1)

        let fileURL = tempDirectory.appending(path: "temp-note.m4a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))

        let cancelled = lifecycle.cancel(hooks: hooks)
        XCTAssertTrue(cancelled)
        XCTAssertEqual(lifecycle.state, .idle)
        XCTAssertFalse(lifecycle.state.isRecording)
        XCTAssertFalse(lifecycle.state.isPresented)
        XCTAssertFalse(lifecycle.state.blocksInteractiveDismissal)
        XCTAssertEqual(spy.discardCount, 1)
        XCTAssertEqual(spy.deletedFilenames, ["temp-note.m4a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        XCTAssertEqual(spy.excerptCancelCount, 1)
        XCTAssertEqual(spy.resumeReasons, [.cancelled])
        XCTAssertEqual(spy.watchStopCount, 1)
        XCTAssertEqual(spy.diagnostics, [.cancelled("capture_cancelled")])
        XCTAssertTrue(spy.persistedNotes.isEmpty)
    }

    func testCancelCaptureDoesNotResumePlaybackWhenNothingWasPaused() {
        let spy = RecorderSpy()
        spy.wasPlaying = false
        spy.startResults = ["silent.m4a"]
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let request = VoiceCaptureRequest(kind: .general, context: nil)
        _ = lifecycle.begin(request: request, hooks: hooks)

        XCTAssertTrue(lifecycle.cancel(hooks: hooks))
        XCTAssertEqual(lifecycle.state, .idle)
        XCTAssertTrue(spy.resumeReasons.isEmpty)
        XCTAssertEqual(spy.discardCount, 1)
        XCTAssertEqual(spy.watchStopCount, 1)
    }

    func testPermissionDeniedMapsDirectlyWithoutStartingRecorder() {
        let spy = RecorderSpy()
        spy.permission = .denied
        spy.wasPlaying = true
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let request = VoiceCaptureRequest(kind: .podcastCapture, context: nil)

        let decision = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(decision, .failed(.permissionDenied, request))
        XCTAssertEqual(lifecycle.state, .failed(.permissionDenied, request))
        XCTAssertTrue(lifecycle.state.isPresented)
        XCTAssertFalse(lifecycle.state.isRecording)
        XCTAssertFalse(lifecycle.state.blocksInteractiveDismissal)
        XCTAssertEqual(lifecycle.state.failure, .permissionDenied)
        XCTAssertTrue(spy.startedRequests.isEmpty)
        XCTAssertEqual(spy.pauseCount, 0)
        XCTAssertEqual(spy.diagnostics, [.failed("microphone_permission_denied")])
    }

    func testUndeterminedPermissionDeniedMapsToPermissionDeniedState() {
        let spy = RecorderSpy()
        spy.permission = .undetermined
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let request = VoiceCaptureRequest(kind: .general, context: nil)

        XCTAssertEqual(lifecycle.begin(request: request, hooks: hooks), .requestPermission(request))
        XCTAssertEqual(lifecycle.state, .idle)

        let resolved = lifecycle.resolvePermission(granted: false, request: request, hooks: hooks)
        XCTAssertEqual(resolved, .failed(.permissionDenied, request))
        XCTAssertEqual(lifecycle.state, .failed(.permissionDenied, request))
        XCTAssertTrue(spy.startedRequests.isEmpty)
        XCTAssertEqual(spy.diagnostics, [.failed("microphone_permission_denied")])
    }

    func testBusyMicrophoneFailsAndRetriesWithPreservedContext() {
        let spy = RecorderSpy()
        spy.microphoneBusy = true
        spy.startResults = ["retry-success.m4a"]
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let context = VoiceNote.Context(eventID: "evt-7", eventTitle: "Design Review")
        let request = VoiceCaptureRequest(kind: .meeting, context: context)

        let first = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(first, .failed(.microphoneBusy, request))
        XCTAssertEqual(lifecycle.state, .failed(.microphoneBusy, request))
        XCTAssertTrue(lifecycle.state.isPresented)
        XCTAssertFalse(lifecycle.state.blocksInteractiveDismissal)
        XCTAssertTrue(spy.startedRequests.isEmpty)
        XCTAssertEqual(spy.diagnostics, [.failed("microphone_in_use")])

        spy.microphoneBusy = false
        let retried = lifecycle.retry(hooks: hooks)
        XCTAssertEqual(retried, .started("retry-success.m4a"))
        XCTAssertEqual(lifecycle.state, .recording(.meeting))
        XCTAssertEqual(spy.startedRequests, [request])
        XCTAssertTrue(lifecycle.state.blocksInteractiveDismissal)
    }

    func testRecorderStartFailureResumesPlaybackCancelsExcerptAndRetries() {
        let spy = RecorderSpy()
        spy.wasPlaying = true
        spy.startResults = [nil, "second-try.m4a"]
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let context = VoiceNote.Context(episodeID: "ep-9", episodeTitle: "Deep Dive", timestamp: 120)
        let request = VoiceCaptureRequest(kind: .podcastCapture, context: context)

        let first = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(first, .failed(.recorderStartFailed, request))
        XCTAssertEqual(lifecycle.state, .failed(.recorderStartFailed, request))
        XCTAssertEqual(spy.pauseCount, 1)
        XCTAssertEqual(spy.resumeReasons, [.aborted])
        XCTAssertEqual(spy.excerptCancelCount, 1)
        XCTAssertEqual(spy.diagnostics, [.failed("recorder_start_failed")])

        let retried = lifecycle.retry(hooks: hooks)
        XCTAssertEqual(retried, .started("second-try.m4a"))
        XCTAssertEqual(lifecycle.state, .recording(.podcastCapture))
        XCTAssertEqual(spy.startedRequests, [request, request])
    }

    func testDismissFailureClearsFailureStateWithoutAffectingActiveRecording() {
        let spy = RecorderSpy()
        spy.microphoneBusy = true
        let hooks = spy.makeHooks(directory: tempDirectory)

        var lifecycle = VoiceCaptureLifecycle()
        let request = VoiceCaptureRequest(kind: .general, context: nil)
        _ = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(lifecycle.state, .failed(.microphoneBusy, request))

        lifecycle.dismissFailure()
        XCTAssertEqual(lifecycle.state, .idle)
        XCTAssertFalse(lifecycle.state.isPresented)

        spy.microphoneBusy = false
        spy.startResults = ["active.m4a"]
        _ = lifecycle.begin(request: request, hooks: hooks)
        XCTAssertEqual(lifecycle.state, .recording(.general))

        lifecycle.dismissFailure()
        XCTAssertEqual(lifecycle.state, .recording(.general))
    }

    func testFailureCopyAndActionsMatchPlainLanguageGuidelines() {
        XCTAssertEqual(VoiceCaptureFailure.permissionDenied.title, "Microphone off")
        XCTAssertNotNil(VoiceCaptureFailure.permissionDenied.message)
        XCTAssertTrue(VoiceCaptureFailure.permissionDenied.showsSettingsAction)
        XCTAssertFalse(VoiceCaptureFailure.permissionDenied.showsRetryAction)

        XCTAssertEqual(VoiceCaptureFailure.microphoneBusy.title, "The microphone is in use.")
        XCTAssertNil(VoiceCaptureFailure.microphoneBusy.message)
        XCTAssertFalse(VoiceCaptureFailure.microphoneBusy.showsSettingsAction)
        XCTAssertTrue(VoiceCaptureFailure.microphoneBusy.showsRetryAction)

        XCTAssertEqual(VoiceCaptureFailure.recorderStartFailed.title, "Couldn’t record audio.")
        XCTAssertNil(VoiceCaptureFailure.recorderStartFailed.message)
        XCTAssertFalse(VoiceCaptureFailure.recorderStartFailed.showsSettingsAction)
        XCTAssertTrue(VoiceCaptureFailure.recorderStartFailed.showsRetryAction)
    }
}
#endif
