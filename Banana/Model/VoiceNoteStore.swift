#if BANANA_MODULE_NOTES
import AVFoundation
import Foundation
import SwiftUI
import os

@MainActor
final class VoiceNoteStore: ObservableObject {
    static let shared = VoiceNoteStore()

    private static let log = Logger(subsystem: "com.boris.banana", category: "voiceNotes")
    private var saveIsUnsafe = false

    enum SyncState: Equatable {
        case idle
        case syncing
        case synced(Date)
        case unavailable
    }

    @Published private(set) var revision = 0
    @Published private(set) var noteCount = 0
    @Published private(set) var archivedCount = 0
    @Published private(set) var storageError: String?
    @Published private(set) var reminderWriteError: String?
    private var repository: NoteRepository?
    private var previewNotes: [VoiceNote]?
    private var noteCache: [UUID: VoiceNote] = [:]
    private let queryCache = NoteQueryCache()
    var notes: [VoiceNote] { previewNotes ?? ((try? repository?.all()) ?? []) }

    func note(_ id: UUID) -> VoiceNote? {
        if let previewNotes { return previewNotes.first { $0.id == id } }
        if let cached = noteCache[id] { return cached }
        guard let value = try? repository?.note(id) else { return nil }
        if noteCache.count >= 32 { noteCache.removeAll(keepingCapacity: true) }
        noteCache[id] = value
        return value
    }
    func allNoteIDs() -> [UUID] { previewNotes?.map(\.id) ?? ((try? repository?.ids()) ?? []) }
    func page(search: String, archived: Bool, offset: Int = 0, limit: Int = 100,
              filter: LiveFilter? = nil, kind: VoiceNote.Kind? = nil, eventID: String? = nil) async throws -> NoteRepository.Page {
        if let previewNotes {
            let matches = queryCache.matching(previewNotes, search: search, archived: archived,
                                              filter: filter, kind: kind, eventID: eventID)
            return NoteRepository.Page(rows: Array(matches.dropFirst(offset).prefix(limit)), total: matches.count)
        }
        guard let repository else { throw NoteRepository.MigrationError.unreadableRecords }
        return try await Task.detached(priority: .userInitiated) {
            try repository.page(search: search, archived: archived, offset: offset,
                                limit: limit, filter: filter, kind: kind, eventID: eventID)
        }.value
    }
    @Published private(set) var captureState: VoiceCaptureState = .idle
    @Published private(set) var syncState: SyncState = .idle
    #if BANANA_FEATURE_VOICE
    @Published private(set) var recordingOrigin: MeetingRecordingOrigin = .manual
    @Published private(set) var recordingMeetingSourceID: String?
    private var failedOrigin: MeetingRecordingOrigin = .manual
    private var failedMeetingSourceID: String?
    #endif
    private var transcribing: Set<UUID> = []

    let recorder = VoiceMemoRecorder()
    private var captureLifecycle = VoiceCaptureLifecycle()
    private var pendingKind: VoiceNote.Kind = .general
    private var captureTrace: DiagnosticSpan?
    private var pendingExcerpt: Task<String?, Never>?
    private var permissionRequestTask: Task<Void, Never>?
    #if os(macOS) && BANANA_FEATURE_VOICE
    private var meetingStartOutputRoute: MeetingOutputRouteSnapshot?
    private var meetingBypassAECByFilename: [String: Bool] = [:]
    #endif

    #if os(iOS)
    private let reminders = RemindersService()
    private var reminderWriteTask: Task<Void, Never>?
    weak var connectivity: PhoneConnectivity?
    private var remoteNoteContext: VoiceNote.Context?
    #endif

    weak var player: PlayerController?
    private(set) var liveContext: VoiceNote.Context?
    private var refreshTask: Task<Void, Never>?

    static var audioDirectory: URL {
        let directory = AppSupport.directory
            .appending(path: "VoiceNotes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        return directory
    }

    private var storeURL: URL {
        Self.audioDirectory.appending(path: "notes.json")
    }

    private init() {
        load()
        Task { [weak self] in
            #if os(iOS)
            self?.ingestWatchInbox()
            #endif
            await self?.resumePendingTranscriptions()
            await self?.refreshFromCloud()
        }
    }

    func matchingNotes(search: String, archived: Bool) -> [VoiceNote] {
        if let previewNotes { return Array(queryCache.matching(previewNotes, search: search, archived: archived).prefix(100)) }
        return (try? repository?.page(search: search, archived: archived).rows) ?? []
    }

    func searchResults(_ search: String, limit: Int, kind: VoiceNote.Kind? = nil, eventID: String? = nil) async -> [VoiceNote] {
        if let previewNotes {
            return Array(queryCache.matching(previewNotes, search: search, archived: false, kind: kind, eventID: eventID).prefix(limit))
        }
        return (try? await repository?.searchResults(search, limit: limit, kind: kind, eventID: eventID)) ?? []
    }

    func notes(forEventID eventID: String) -> [VoiceNote] {
        guard !eventID.isEmpty else { return [] }
        if let previewNotes {
            return previewNotes.filter { $0.context?.eventID == eventID && $0.archivedAt == nil }
                .sorted { $0.createdAt > $1.createdAt }
        }
        return (try? repository?.notes(forEventID: eventID))?.filter { $0.archivedAt == nil } ?? []
    }

    #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
    func injectStress(_ values: [VoiceNote]) {
        let wasPreview = previewNotes != nil
        let previousRevision = revision
        previewNotes = nil
        _ = storeBatch(values)
        if wasPreview && revision == previousRevision {
            noteCache.removeAll()
            queryCache.invalidate()
            refreshCounts()
            revision &+= 1
        }
    }
    #endif

    var capturing: VoiceNote.Kind? { captureState.capturingKind }
    var isRecording: Bool { captureState.isRecording }
    var isCapturePresented: Bool { captureState.isPresented }

    #if os(iOS)
    private var resumeWhenInterruptionEnds = false
    private(set) var lastInterruptedFinish: Date?

    func takeResumeWhenInterruptionEnds() -> Bool {
        defer { resumeWhenInterruptionEnds = false }
        return resumeWhenInterruptionEnds
    }

    func resumePlaybackWhenDone() { captureLifecycle.markResumeAfter() }

    var justEndedByInterruption: Bool {
        lastInterruptedFinish.map { Date().timeIntervalSince($0) < 8 } ?? false
    }
    #endif

    private static var currentDeviceSource: VoiceNote.Source {
        #if os(iOS)
        return .iPhone
        #else
        return .mac
        #endif
    }

    #if BANANA_FEATURE_VOICE
    func beginMeetingCapture(
        for meeting: MeetingInfo,
        attendees: [String]? = nil,
        origin: MeetingRecordingOrigin = .manual,
        sourceID: String? = nil
    ) {
        let names = attendees ?? meeting.attendees.compactMap {
            let candidate = $0.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return candidate?.isEmpty == false ? candidate : $0.email
        }
        let context = VoiceNote.Context(
            eventID: meeting.id,
            eventTitle: meeting.title,
            eventStart: meeting.start,
            attendees: names.isEmpty ? nil : names
        )
        beginCapture(kind: .meeting, context: context, origin: origin, sourceID: sourceID)
    }

    func beginDetectedMeetingCapture(
        title: String?,
        eventID: String?,
        attendees: [String],
        origin: MeetingRecordingOrigin,
        sourceID: String?
    ) {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = VoiceNote.Context(
            eventID: eventID,
            eventTitle: trimmedTitle?.isEmpty == false ? trimmedTitle : nil,
            eventStart: Date(),
            attendees: attendees.isEmpty ? nil : attendees
        )
        beginCapture(kind: .meeting, context: context, origin: origin, sourceID: sourceID)
    }

    func beginCapture(
        kind: VoiceNote.Kind = .podcastCapture,
        context: VoiceNote.Context? = nil,
        parent: DiagnosticTraceContext? = nil,
        origin: MeetingRecordingOrigin,
        sourceID: String? = nil
    ) {
        performBeginCapture(kind: kind, context: context, parent: parent, origin: origin, sourceID: sourceID)
    }
    #endif

    func beginCapture(
        kind: VoiceNote.Kind = .podcastCapture,
        context: VoiceNote.Context? = nil,
        parent: DiagnosticTraceContext? = nil
    ) {
        #if BANANA_FEATURE_VOICE
        performBeginCapture(kind: kind, context: context, parent: parent, origin: .manual, sourceID: nil)
        #else
        performBeginCapture(kind: kind, context: context, parent: parent)
        #endif
    }

    private static func currentMicrophonePermission() -> VoiceMicrophonePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            .granted
        case .denied:
            .denied
        case .undetermined:
            .undetermined
        @unknown default:
            .undetermined
        }
    }

    private func makeCaptureHooks(
        parent: DiagnosticTraceContext?,
        request: VoiceCaptureRequest?,
        configureMeeting: @escaping () -> Void = {},
        storeFailedMeeting: @escaping () -> Void = {},
        clearFailedMeeting: @escaping () -> Void = {}
    ) -> VoiceCaptureLifecycle.Hooks {
        VoiceCaptureLifecycle.Hooks(
            permission: { Self.currentMicrophonePermission() },
            isMicrophoneBusy: {
                #if os(iOS) && BANANA_FEATURE_VOICE
                VoiceSession.inUse
                #else
                false
                #endif
            },
            pausePlayback: { [weak self] in
                guard let self else { return false }
                if let player = self.player, player.isPlaying {
                    player.setPlaying(false, reason: "voice note")
                    return true
                }
                #if os(iOS)
                return self.player?.takePendingInterruptionResume() ?? false
                #else
                return false
                #endif
            },
            resumePlayback: { [weak self] reason in
                let label = reason == .cancelled ? "voice note cancelled" : "voice note aborted"
                self?.player?.setPlaying(true, reason: label)
            },
            startRecorder: { [weak self] captureRequest in
                guard let self else { return nil }
                let source = Self.currentDeviceSource
                let trace = DiagnosticJournal.shared.startSpan(
                    "voiceNote.capture",
                    parent: parent,
                    attributes: [
                        "source": source.rawValue,
                        "kind": captureRequest.kind.rawValue,
                        "remote_trigger": parent == nil ? "false" : "true",
                    ])
                self.captureTrace = trace

                if let context = captureRequest.context {
                    self.liveContext = context
                    self.pendingExcerpt = nil
                } else if captureRequest.kind == .podcastCapture {
                    self.liveContext = self.snapshotPodcastContextFast()
                } else {
                    self.liveContext = nil
                    self.pendingExcerpt = nil
                }
                self.pendingKind = captureRequest.kind
                configureMeeting()

                let startedFilename: String?
                #if os(macOS) && BANANA_FEATURE_VOICE
                self.meetingStartOutputRoute = (captureRequest.kind == .meeting)
                    ? MacAudioDeviceManager.currentOutputRouteSnapshot()
                    : nil
                if captureRequest.kind == .meeting {
                    let sysAudioEnabled = UserDefaults.standard.object(forKey: "meetingSystemAudioEnabled") as? Bool ?? true
                    let preferredMic = MacAudioDeviceManager.preferredInputDeviceIDForCapture()
                    startedFilename = self.recorder.startMeetingCapture(
                        parent: trace.context,
                        captureSystemAudio: sysAudioEnabled,
                        preferredInputDeviceID: preferredMic
                    )
                } else {
                    startedFilename = self.recorder.start(parent: trace.context)
                }
                #else
                startedFilename = self.recorder.start(parent: trace.context)
                #endif

                guard let filename = startedFilename else {
                    #if os(macOS) && BANANA_FEATURE_VOICE
                    self.meetingStartOutputRoute = nil
                    #endif
                    self.liveContext = nil
                    #if BANANA_FEATURE_VOICE
                    self.recordingOrigin = .manual
                    self.recordingMeetingSourceID = nil
                    #endif
                    storeFailedMeeting()
                    return nil
                }
                clearFailedMeeting()
                return filename
            },
            discardRecorder: { [weak self] in
                guard let self else { return }
                #if os(macOS) && BANANA_FEATURE_VOICE
                self.meetingStartOutputRoute = nil
                #endif
                self.liveContext = nil
                #if BANANA_FEATURE_VOICE
                self.recordingOrigin = .manual
                self.recordingMeetingSourceID = nil
                #endif
                self.recorder.discard()
            },
            deleteAudioFile: { [weak self] filename in
                #if os(macOS) && BANANA_FEATURE_VOICE
                self?.meetingBypassAECByFilename.removeValue(forKey: filename)
                #endif
                try? FileManager.default.removeItem(at: Self.audioDirectory.appending(path: filename))
            },
            cancelPendingExcerpt: { [weak self] in
                self?.pendingExcerpt?.cancel()
                self?.pendingExcerpt = nil
            },
            notifyWatchStart: { [weak self] in
                #if os(iOS)
                self?.connectivity?.sendNoteStart(parent: self?.captureTrace?.context)
                #endif
            },
            notifyWatchStop: { [weak self] in
                #if os(iOS)
                self?.connectivity?.sendNoteStop(parent: self?.captureTrace?.context)
                #endif
            },
            recordDiagnostic: { [weak self] outcome in
                guard let self else { return }
                let trace: DiagnosticSpan
                if let existing = self.captureTrace {
                    trace = existing
                    self.captureTrace = nil
                } else {
                    let kind = request?.kind ?? self.pendingKind
                    trace = DiagnosticJournal.shared.startSpan(
                        "voiceNote.capture",
                        parent: parent,
                        attributes: [
                            "source": Self.currentDeviceSource.rawValue,
                            "kind": kind.rawValue,
                            "remote_trigger": parent == nil ? "false" : "true",
                        ])
                }
                switch outcome {
                case .failed(let reason):
                    storeFailedMeeting()
                    DiagnosticJournal.shared.finish(trace, status: .failed, reason: reason)
                case .cancelled(let reason):
                    DiagnosticJournal.shared.finish(trace, status: .cancelled, reason: reason)
                }
            }
        )
    }

    #if BANANA_FEATURE_VOICE
    private func performBeginCapture(
        kind: VoiceNote.Kind,
        context: VoiceNote.Context?,
        parent: DiagnosticTraceContext?,
        origin: MeetingRecordingOrigin,
        sourceID: String?
    ) {
        guard !captureState.isRecording else { finishCapture(); return }
        permissionRequestTask?.cancel()
        permissionRequestTask = nil

        let request = VoiceCaptureRequest(kind: kind, context: context)
        let hooks = makeCaptureHooks(
            parent: parent,
            request: request,
            configureMeeting: { [weak self] in
                guard let self else { return }
                self.recordingOrigin = kind == .meeting ? origin : .manual
                self.recordingMeetingSourceID = kind == .meeting ? sourceID : nil
            },
            storeFailedMeeting: { [weak self] in
                self?.failedOrigin = origin
                self?.failedMeetingSourceID = sourceID
            },
            clearFailedMeeting: { [weak self] in
                self?.failedOrigin = .manual
                self?.failedMeetingSourceID = nil
            }
        )
        let decision = captureLifecycle.begin(request: request, hooks: hooks)
        captureState = captureLifecycle.state

        if case .requestPermission(let pendingRequest) = decision {
            permissionRequestTask = Task { @MainActor [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                guard let self, !Task.isCancelled else { return }
                self.permissionRequestTask = nil
                _ = self.captureLifecycle.resolvePermission(granted: granted, request: pendingRequest, hooks: hooks)
                self.captureState = self.captureLifecycle.state
            }
        }
    }
    #else
    private func performBeginCapture(
        kind: VoiceNote.Kind,
        context: VoiceNote.Context?,
        parent: DiagnosticTraceContext?
    ) {
        guard !captureState.isRecording else { finishCapture(); return }
        permissionRequestTask?.cancel()
        permissionRequestTask = nil

        let request = VoiceCaptureRequest(kind: kind, context: context)
        let hooks = makeCaptureHooks(parent: parent, request: request)
        let decision = captureLifecycle.begin(request: request, hooks: hooks)
        captureState = captureLifecycle.state

        if case .requestPermission(let pendingRequest) = decision {
            permissionRequestTask = Task { @MainActor [weak self] in
                let granted = await AVAudioApplication.requestRecordPermission()
                guard let self, !Task.isCancelled else { return }
                self.permissionRequestTask = nil
                _ = self.captureLifecycle.resolvePermission(granted: granted, request: pendingRequest, hooks: hooks)
                self.captureState = self.captureLifecycle.state
            }
        }
    }
    #endif

    func cancelCapture() {
        permissionRequestTask?.cancel()
        permissionRequestTask = nil
        #if BANANA_FEATURE_VOICE
        failedOrigin = .manual
        failedMeetingSourceID = nil
        #endif
        let hooks = makeCaptureHooks(parent: nil, request: nil)
        _ = captureLifecycle.cancel(hooks: hooks)
        captureState = captureLifecycle.state
    }

    func retryCapture() {
        guard case .failed(_, let request) = captureState else { return }
        #if BANANA_FEATURE_VOICE
        let origin = failedOrigin
        let sourceID = failedMeetingSourceID
        failedOrigin = .manual
        failedMeetingSourceID = nil
        captureLifecycle.dismissFailure()
        captureState = captureLifecycle.state
        beginCapture(kind: request.kind, context: request.context, origin: origin, sourceID: sourceID)
        #else
        captureLifecycle.dismissFailure()
        captureState = captureLifecycle.state
        beginCapture(kind: request.kind, context: request.context)
        #endif
    }

    func dismissCaptureFailure() {
        guard case .failed = captureState else { return }
        #if BANANA_FEATURE_VOICE
        failedOrigin = .manual
        failedMeetingSourceID = nil
        #endif
        captureLifecycle.dismissFailure()
        captureState = captureLifecycle.state
    }

    func finishCapture(interrupted: Bool = false) {
        guard capturing != nil, let filename = captureLifecycle.activeFilename else { return }
        #if os(macOS) && BANANA_FEATURE_VOICE
        if capturing == .meeting, let startRoute = meetingStartOutputRoute {
            let endRoute = MacAudioDeviceManager.currentOutputRouteSnapshot()
            let disposition = MeetingAECOutputRouteClassifier.classify(first: startRoute, second: endRoute)
            meetingBypassAECByFilename[filename] = (disposition == .physicallyClosed)
        }
        meetingStartOutputRoute = nil
        #endif
        let result = recorder.stop()
        let trace = captureTrace
        let shouldResume = captureLifecycle.resumeAfter
        captureLifecycle.complete()
        captureState = captureLifecycle.state
        #if BANANA_FEATURE_VOICE
        recordingOrigin = .manual
        recordingMeetingSourceID = nil
        #endif
        #if os(iOS)
        if interrupted { lastInterruptedFinish = Date() }
        connectivity?.sendNoteStop(parent: trace?.context)
        if shouldResume {
            if interrupted {
                resumeWhenInterruptionEnds = true
            } else {
                player?.setPlaying(true, reason: "voice note done")
            }
        }
        #else
        if shouldResume {
            player?.setPlaying(true, reason: "voice note done")
        }
        #endif

        let source = Self.currentDeviceSource
        guard result.containsPlayableAudio else {
            #if os(macOS) && BANANA_FEATURE_VOICE
            meetingBypassAECByFilename.removeValue(forKey: filename)
            #endif
            let now = Date()
            let kind = pendingKind
            let context = liveContext
            let excerptTask = pendingExcerpt
            let diagnosticAttributes = result.diagnosticAttributes
            liveContext = nil
            pendingExcerpt = nil
            captureTrace = nil
            let failedNote = VoiceNote(
                createdAt: now,
                updatedAt: now,
                audioFilename: filename,
                kind: kind,
                source: source,
                context: context,
                status: .failed,
                traceparent: trace?.context.traceparent)

            let noteID = failedNote.id
            persist(failedNote)
            if let trace {
                DiagnosticJournal.shared.finish(
                    trace,
                    status: .failed,
                    reason: "captured_file_has_no_playable_audio",
                    attributes: diagnosticAttributes)
            }
            applyExcerptWhenReady(excerptTask, toNoteID: noteID)
            return
        }

        guard result.playableDuration >= 0.6 else {
            #if os(macOS) && BANANA_FEATURE_VOICE
            meetingBypassAECByFilename.removeValue(forKey: filename)
            #endif
            try? FileManager.default.removeItem(
                at: Self.audioDirectory.appending(path: filename))
            if let trace {
                DiagnosticJournal.shared.finish(
                    trace,
                    status: .cancelled,
                    reason: "capture_too_short",
                    attributes: result.diagnosticAttributes)
            }
            liveContext = nil
            pendingExcerpt = nil
            captureTrace = nil
            return
        }

        let now = Date()
        let kind = pendingKind
        let context = liveContext
        let excerptTask = pendingExcerpt
        let diagnosticAttributes = result.diagnosticAttributes
        liveContext = nil
        pendingExcerpt = nil
        captureTrace = nil

        let note = VoiceNote(
            createdAt: now,
            updatedAt: now,
            audioFilename: filename,
            kind: kind,
            source: source,
            context: context,
            traceparent: trace?.context.traceparent)

        let noteID = note.id
        persist(note)
        if let trace {
            DiagnosticJournal.shared.finish(
                trace,
                status: .succeeded,
                reason: "audio_validated_and_note_persisted",
                attributes: diagnosticAttributes)
        }
        Task { await self.transcribe(noteID) }
        applyExcerptWhenReady(excerptTask, toNoteID: noteID)
    }

    private func applyExcerptWhenReady(_ excerptTask: Task<String?, Never>?, toNoteID noteID: UUID) {
        guard let excerptTask else { return }
        Task { @MainActor [weak self] in
            guard let self,
                  let excerpt = await excerptTask.value, !excerpt.isEmpty,
                  var edited = self.note(noteID) else { return }
            edited.context?.transcriptExcerpt = excerpt
            edited.updatedAt = Date()
            self.persist(edited)
        }
    }

    private func snapshotPodcastContext() -> VoiceNote.Context? {
        guard let player, let episode = player.currentEpisode else { return nil }
        let timestamp = player.preciseTime()
        let excerpt = TranscriptStore.shared.transcript(for: episode.id)?.excerpt(around: timestamp)
        return VoiceNote.Context(
            episodeID: episode.id,
            episodeTitle: episode.title,
            podcastTitle: player.currentPodcastTitle,
            timestamp: timestamp,
            transcriptExcerpt: excerpt?.isEmpty == false ? excerpt : nil)
    }

    private func snapshotPodcastContextFast() -> VoiceNote.Context? {
        guard let player, let episode = player.currentEpisode else { return nil }
        let timestamp = player.preciseTime()
        let episodeID = episode.id
        pendingExcerpt = Task {
            let excerpt = await TranscriptStore.shared.localTranscriptAsync(for: episodeID)?
                .excerpt(around: timestamp)
            return excerpt?.isEmpty == false ? excerpt : nil
        }
        return VoiceNote.Context(
            episodeID: episodeID,
            episodeTitle: episode.title,
            podcastTitle: player.currentPodcastTitle,
            timestamp: timestamp,
            transcriptExcerpt: nil)
    }

    private func transcribe(_ id: UUID) async {
        guard !transcribing.contains(id),
              var initial = note(id) else { return }
        transcribing.insert(id)
        defer { transcribing.remove(id) }
        let parent = initial.traceparent
            .flatMap(DiagnosticTraceContext.init(traceparent:))
        #if os(macOS)
        let useParakeet = TranscriptionService.parakeetAvailable
        #else
        let useParakeet = (LocalTranscriptionEngine.selected == .parakeet || initial.kind == .meeting) && TranscriptionService.parakeetAvailable
        #endif
        let started = ContinuousClock.now
        var outcome = "failure"
        defer {
            PerformanceTelemetry.shared.timed(.transcription, since: started, outcome: Task.isCancelled ? "cancelled" : outcome,
                                              source: useParakeet ? .parakeet : .appleSpeech)
        }
        let trace = DiagnosticJournal.shared.startSpan(
            "voiceNote.transcription",
            parent: parent,
            attributes: [
                "note_id": id.uuidString.lowercased(),
                "engine": useParakeet ? LocalTranscriptionEngine.parakeet.rawValue : LocalTranscriptionEngine.apple.rawValue,
            ])

        guard let url = audioURL(for: initial), FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            initial.status = .failed
            initial.updatedAt = Date()
            persist(initial)
            DiagnosticJournal.shared.finish(
                trace,
                status: .failed,
                reason: "audio_file_missing")
            return
        }

        #if !BANANA_PUBLIC && BANANA_FEATURE_VOICE
        Task(priority: .utility) {
            await PersonalVocabularyRefresher.shared.refreshIfNeeded()
        }
        #endif
        #if BANANA_FEATURE_VOICE
        let meetingTerms = VoiceVocabulary.shared.meetingBoostTerms(
            eventTitle: initial.context?.eventTitle,
            attendees: initial.context?.attendees ?? []
        )
        #endif

        do {
            var words: [TranscriptWord]
            var detectedSpeakerNames: [Int: String]? = nil
            #if BANANA_FEATURE_VOICE
            let aliases = VoiceVocabulary.currentAliases()
            #endif

            #if os(macOS) && BANANA_FEATURE_VOICE
            if let dual = dualTrackURLs(for: initial.audioFilename) {
                if let sysURL = dual.system {
                    let cleanedMicURL = dual.mic.deletingPathExtension().appendingPathExtension("clean.caf")
                    defer { try? FileManager.default.removeItem(at: cleanedMicURL) }
                    let skipAEC = meetingBypassAECByFilename.removeValue(forKey: initial.audioFilename) ?? false
                    try await MeetingNeuralAEC.processAndMix(
                        micURL: dual.mic,
                        systemURL: sysURL,
                        cleanedMicURL: cleanedMicURL,
                        outputM4AURL: url,
                        skipAEC: skipAEC
                    )
                    let micWords = try await TranscriptionService.transcribeParakeet(
                        fileURL: cleanedMicURL,
                        vocabularyTerms: meetingTerms
                    )
                    let sysWords = try await TranscriptionService.transcribeParakeet(
                        fileURL: sysURL,
                        vocabularyTerms: meetingTerms
                    )
                    var micTurns: [SpeakerTurn]?
                    var sysTurns: [SpeakerTurn]?
                    #if canImport(FluidAudio)
                    if SpeakerLabelling.available && !sysWords.isEmpty {
                        sysTurns = try? await FluidDiarizer().diarize(fileURL: sysURL, progress: nil)
                    }
                    if SpeakerLabelling.enabled && TranscriptionService.duration(of: cleanedMicURL) >= 15 {
                        micTurns = try? await FluidDiarizer().diarize(fileURL: cleanedMicURL, progress: nil)
                    }
                    #endif
                    let merged = SpeakerAttribution.mergeDualChannel(
                        micWords: micWords,
                        micDiarization: micTurns,
                        systemWords: sysWords,
                        systemDiarization: sysTurns
                    )
                    words = merged.words
                    let namedSpeakers = SpeakerAttribution.applyCalendarAttendeeNames(
                        speakerNames: merged.speakerNames,
                        words: words,
                        attendees: initial.context?.attendees ?? []
                    )
                    detectedSpeakerNames = namedSpeakers.isEmpty ? nil : namedSpeakers
                    try? FileManager.default.removeItem(at: dual.mic)
                    try? FileManager.default.removeItem(at: sysURL)
                } else {
                    meetingBypassAECByFilename.removeValue(forKey: initial.audioFilename)
                    words = try await TranscriptionService.transcribeParakeet(
                        fileURL: dual.mic,
                        vocabularyTerms: meetingTerms
                    )
                    if !words.isEmpty && (SpeakerLabelling.enabled || (initial.kind == .meeting && SpeakerLabelling.available)) {
                        #if canImport(FluidAudio)
                        if let turns = try? await FluidDiarizer().diarize(fileURL: dual.mic, progress: nil), !turns.isEmpty {
                            words = Diarization.label(words, with: turns)
                        }
                        #endif
                    }
                    try? FileManager.default.removeItem(at: dual.mic)
                }
            } else {
                if useParakeet {
                    words = try await TranscriptionService.transcribeParakeet(
                        fileURL: url,
                        vocabularyTerms: meetingTerms
                    )
                } else {
                    words = try await TranscriptionService.transcribeOnDevice(
                        fileURL: url,
                        contextualStrings: Array(meetingTerms.prefix(90))
                    )
                }
                if !words.isEmpty && (SpeakerLabelling.enabled || (initial.kind == .meeting && SpeakerLabelling.available)) {
                    #if canImport(FluidAudio)
                    if let turns = try? await FluidDiarizer().diarize(fileURL: url, progress: nil), !turns.isEmpty {
                        words = Diarization.label(words, with: turns)
                    }
                    #endif
                }
            }
            #else
            if useParakeet {
                #if BANANA_FEATURE_VOICE
                words = try await TranscriptionService.transcribeParakeet(
                    fileURL: url,
                    vocabularyTerms: meetingTerms
                )
                #else
                words = try await TranscriptionService.transcribeParakeet(fileURL: url)
                #endif
            } else {
                #if BANANA_FEATURE_VOICE
                words = try await TranscriptionService.transcribeOnDevice(
                    fileURL: url,
                    contextualStrings: Array(meetingTerms.prefix(90))
                )
                #else
                words = try await TranscriptionService.transcribeOnDevice(fileURL: url)
                #endif
            }
            if !words.isEmpty && (SpeakerLabelling.enabled || (initial.kind == .meeting && SpeakerLabelling.available)) {
                #if canImport(FluidAudio)
                if let turns = try? await FluidDiarizer().diarize(fileURL: url, progress: nil), !turns.isEmpty {
                    words = Diarization.label(words, with: turns)
                }
                #endif
            }
            #endif

            #if BANANA_FEATURE_VOICE
            words = VoiceVocabulary.correct(words: words, terms: meetingTerms, aliases: aliases)
            #endif
            let text = words.map(\.text).joined(separator: " ")
            guard var current = note(id) else {
                outcome = "cancelled"
                DiagnosticJournal.shared.finish(
                    trace,
                    status: .cancelled,
                    reason: "note_deleted_during_transcription")
                return
            }
            current.timedWords = words.isEmpty ? nil : words
            if let detectedSpeakerNames, current.speakerNames == nil {
                current.speakerNames = detectedSpeakerNames
            }
            current.transcript = text
            current.status = text.isEmpty ? .failed : .transcribed
            current.updatedAt = Date()
            let saved = persist(current)
            outcome = !saved ? "failure" : text.isEmpty ? "empty" : "success"
            DiagnosticJournal.shared.finish(
                trace,
                status: text.isEmpty ? .failed : .succeeded,
                reason: text.isEmpty ? "transcript_empty" : "transcription_persisted",
                attributes: [
                    "word_count": String(words.count),
                    "character_count": String(text.count),
                ])
        } catch {
            guard var current = note(id) else {
                outcome = "cancelled"
                DiagnosticJournal.shared.finish(
                    trace,
                    status: .cancelled,
                    reason: "note_deleted_during_transcription")
                return
            }
            current.status = .failed
            current.updatedAt = Date()
            persist(current)
            PlaybackDiagnostics.shared.log("voice note: transcription failed", "\(error)")
            DiagnosticJournal.shared.finish(
                trace,
                status: .failed,
                reason: "transcription_failed",
                attributes: ["error": error.localizedDescription])
        }
    }

    private func resumePendingTranscriptions() async {
        let pending = previewNotes?.filter { $0.status == .pendingTranscription }.map(\.id)
            ?? ((try? repository?.ids(pending: true)) ?? [])
        for id in pending { await transcribe(id) }
    }

    @discardableResult
    func addAssistantNote(id: UUID, text: String) throws -> UUID {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4000 else {
            throw AssistantFailure(message: "A note must contain between 1 and 4,000 characters.")
        }
        if let existing = self.note(id) {
            guard existing.transcript == trimmed else {
                throw AssistantFailure(message: "This note action has already been used for different text.")
            }
            return id
        }
        guard !saveIsUnsafe else { throw AssistantFailure(message: "Notes cannot be saved until the existing notes file is recovered.") }
        let now = Date()
        let note = VoiceNote(id: id, createdAt: now, updatedAt: now, audioFilename: "", transcript: trimmed,
                             kind: .general, status: .transcribed)
        guard persist(note) else {
            throw AssistantFailure(message: storageError ?? "The note could not be saved. Your draft is still available.")
        }
        return id
    }

    func currentPodcastContext() -> VoiceNote.Context? {
        #if os(iOS)
        return snapshotPodcastContext()
        #else
        return nil
        #endif
    }

    @discardableResult
    func addWrittenNote(_ text: String, context: VoiceNote.Context?) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let now = Date()
        #if os(iOS)
        let source: VoiceNote.Source? = .iPhone
        #else
        let source: VoiceNote.Source? = nil
        #endif
        let note = VoiceNote(
            createdAt: now,
            updatedAt: now,
            audioFilename: "",
            transcript: trimmed,
            kind: .general,
            source: source,
            context: context,
            status: .transcribed)
        return persist(note) ? note.id : nil
    }

    @discardableResult func updateText(_ id: UUID, to text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var edited = note(id) else { return false }
        guard edited.transcript != trimmed else { return true }
        edited.transcript = trimmed
        edited.status = .transcribed
        edited.updatedAt = Date()
        guard persist(edited) else { return false }
        return true
    }

    @discardableResult func updateUserNotes(_ id: UUID, to text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = trimmed.isEmpty ? nil : text
        guard var edited = note(id) else { return false }
        guard edited.userNotes != normalized else { return true }
        edited.userNotes = normalized
        edited.updatedAt = Date()
        return persist(edited)
    }

    @discardableResult func renameSpeaker(_ id: UUID, speaker: Int, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var edited = note(id) else { return false }
        var map = edited.speakerNames ?? [:]
        if trimmed.isEmpty {
            map.removeValue(forKey: speaker)
        } else {
            map[speaker] = trimmed
        }
        let next: [Int: String]? = map.isEmpty ? nil : map
        guard edited.speakerNames != next else { return true }
        edited.speakerNames = next
        edited.updatedAt = Date()
        return persist(edited)
    }

    @discardableResult func updateSummary(_ id: UUID, summary: MeetingSummary) -> Bool {
        guard var edited = note(id) else { return false }
        edited.summary = summary
        edited.updatedAt = Date()
        return persist(edited)
    }

    func setArchived(_ id: UUID, _ archived: Bool) {
        guard var edited = note(id) else { return }
        edited.archivedAt = archived ? Date() : nil
        edited.updatedAt = Date()
        persist(edited)
    }

    func retry(_ id: UUID) {
        guard var edited = note(id),
              edited.status == .failed else { return }
        edited.status = .pendingTranscription
        edited.updatedAt = Date()
        persist(edited)
        Task { await transcribe(id) }
    }

    func retryReminderWrites() {
        #if os(iOS)
        scheduleReminderWrites()
        #endif
    }

    #if os(iOS)
    private func scheduleReminderWrites() {
        guard previewNotes == nil, reminderWriteTask == nil else { return }
        reminderWriteTask = Task { [weak self] in
            guard let self else { return }
            defer { self.reminderWriteTask = nil }
            do {
                while let batch = try self.repository?.pendingReminders(), !batch.isEmpty {
                    var progressed = false
                    for note in batch {
                        guard let id = await self.reminders.writeNoteReminder(
                            noteID: note.id, previousID: note.reminderID,
                            title: self.reminderTitle(note), notes: self.reminderBody(note),
                            stillCurrent: { self.note(note.id) == note }) else {
                            self.reminderWriteError = "Notes saved. Reminders sync pending."
                            continue
                        }
                        if let saved = try self.repository?.acknowledgeReminder(for: note, identifier: id) {
                            self.noteCache[note.id] = saved
                            self.upload(saved)
                            progressed = true
                        }
                        await Task.yield()
                    }
                    guard progressed else { break }
                }
                if try self.repository?.pendingReminders(limit: 1).isEmpty == true { self.reminderWriteError = nil }
            } catch {
                self.reminderWriteError = "Note saved. Reminders sync pending. \(error.localizedDescription)"
            }
        }
    }

    private func reminderTitle(_ note: VoiceNote) -> String {
        if let transcript = note.transcript, !transcript.isEmpty {
            return String(transcript.prefix(120))
        }
        return note.status == .failed
            ? "🎙️ Voice note — couldn’t transcribe"
            : "🎙️ Voice note — transcribing…"
    }

    private func reminderBody(_ note: VoiceNote) -> String {
        var lines: [String] = []
        if let anchor = note.context?.anchorLine { lines.append(anchor) }
        if let excerpt = note.context?.transcriptExcerpt, !excerpt.isEmpty {
            lines.append("“…\(excerpt)…”")
        }
        lines.append("— captured with Banana")
        return lines.joined(separator: "\n\n")
    }

    func snapshotContextForRemoteNote() {
        guard let player, let episode = player.currentEpisode else {
            remoteNoteContext = nil
            return
        }
        remoteNoteContext = VoiceNote.Context(episodeID: episode.id, episodeTitle: episode.title,
                                              podcastTitle: player.currentPodcastTitle,
                                              timestamp: player.preciseTime(), transcriptExcerpt: nil)
    }

    nonisolated static let watchInbox = VoiceNoteHandoff(
        folder: AppSupport.directory.appending(path: "WatchVoiceNotes", directoryHint: .isDirectory))

    func ingestWatchInbox() {
        guard previewNotes == nil, repository != nil else { return }
        for item in Self.watchInbox.items() { ingestWatchNote(item) }
    }

    private func ingestWatchNote(_ item: VoiceNoteHandoff.Item) {
        let meta = item.meta
        let parent = (meta["traceparent"] as? String)
            .flatMap(DiagnosticTraceContext.init(traceparent:))
        let trace = DiagnosticJournal.shared.startSpan(
            "voiceNote.ingest",
            parent: parent,
            attributes: ["source": "watchOS"])
        var saved: (id: UUID, playable: Bool, attributes: [String: String], excerpt: Task<String?, Never>?)?
        let delivery = Self.watchInbox.deliver(item, into: Self.audioDirectory, known: { note($0) != nil }) { id, audio in
            let inspection = NoteRecordingResult.inspect(
                url: audio,
                reportedDuration: meta["reportedDuration"] as? TimeInterval ?? 0)
            var context: VoiceNote.Context?
            if let episodeID = meta["episodeID"] as? String, !episodeID.isEmpty {
                context = VoiceNote.Context(
                    episodeID: episodeID,
                    episodeTitle: (meta["episodeTitle"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    podcastTitle: nil,
                    timestamp: meta["timestamp"] as? TimeInterval,
                    transcriptExcerpt: nil)
            } else {
                context = remoteNoteContext
            }
            let createdAt = (meta["recordedAt"] as? TimeInterval)
                .map { Date(timeIntervalSince1970: $0) } ?? Date()
            let playable = inspection.containsPlayableAudio
            let note = VoiceNote(
                id: id,
                createdAt: createdAt,
                updatedAt: Date(),
                audioFilename: audio.lastPathComponent,
                kind: .podcastCapture,
                source: .watch,
                context: context,
                status: playable ? .pendingTranscription : .failed,
                traceparent: trace.context.traceparent)
            guard persist(note) else { return false }
            remoteNoteContext = nil
            var excerpt: Task<String?, Never>?
            if let episodeID = context?.episodeID, let timestamp = context?.timestamp {
                excerpt = Task {
                    let excerpt = await TranscriptStore.shared.localTranscriptAsync(for: episodeID)?
                        .excerpt(around: timestamp)
                    return excerpt?.isEmpty == false ? excerpt : nil
                }
            }
            saved = (id, playable, inspection.diagnosticAttributes, excerpt)
            PlaybackDiagnostics.shared.log(
                "voice note: ingested from Watch",
                note.context?.anchorLine.map(PlaybackDiagnostics.personal) ?? "no context")
            return true
        }
        switch delivery {
        case .stored:
            guard let saved else { return }
            if saved.playable { Task { await self.transcribe(saved.id) } }
            DiagnosticJournal.shared.finish(
                trace,
                status: saved.playable ? .succeeded : .failed,
                reason: saved.playable
                    ? "audio_validated_and_note_persisted"
                    : "received_file_has_no_playable_audio",
                attributes: saved.attributes)
            applyExcerptWhenReady(saved.excerpt, toNoteID: saved.id)
        case .duplicate:
            DiagnosticJournal.shared.finish(trace, status: .succeeded, reason: "already_ingested")
        case .arriving:
            DiagnosticJournal.shared.finish(trace, status: .cancelled, reason: "audio_still_arriving")
        case .failed:
            PlaybackDiagnostics.shared.log("voice note", "a Watch note could not be saved yet; it stays in the inbox for the next launch")
            DiagnosticJournal.shared.finish(trace, status: .failed, reason: "persist_failed_kept_in_inbox")
        }
    }
    #endif

    func delete(_ id: UUID) {
        guard let note = note(id), storeBatch([], removing: [id]) else { return }
        removeAudio(of: note)
        SyncReport.deleted(VoiceNoteAdapter.type, [id.uuidString])
        let deletedAt = Date()
        Task.detached(priority: .utility) {
            VoiceNoteCloudFiles.delete(id: id, at: deletedAt)
        }
    }

    func audioURL(for note: VoiceNote) -> URL? {
        let name = note.audioFilename
        guard !name.isEmpty, (name as NSString).lastPathComponent == name, name != "..", name != "." else { return nil }
        return Self.audioDirectory.appending(path: name)
    }

    func ensureAudio(for note: VoiceNote) async -> URL? {
        guard let url = audioURL(for: note) else { return nil }
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return url }
        guard SpaceSyncFlag.isOn,
              await SpaceSyncLaunch.ensureBlob(type: VoiceNoteAdapter.type, id: note.id.uuidString,
                                               field: VoiceNoteAdapter.audioField) else { return nil }
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    func hasAudio(for note: VoiceNote) -> Bool {
        audioURL(for: note).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
    }

    private func dualTrackURLs(for audioFilename: String) -> (mic: URL, system: URL?)? {
        guard !audioFilename.isEmpty else { return nil }
        let stem = (audioFilename as NSString).deletingPathExtension
        let mic = Self.audioDirectory.appending(path: "\(stem)-mic.caf")
        guard FileManager.default.fileExists(atPath: mic.path(percentEncoded: false)) else { return nil }
        let sys = Self.audioDirectory.appending(path: "\(stem)-sys.caf")
        let hasSys = FileManager.default.fileExists(atPath: sys.path(percentEncoded: false))
        return (mic, hasSys ? sys : nil)
    }

    private func removeAudio(of note: VoiceNote) {
        guard let url = audioURL(for: note) else { return }
        try? FileManager.default.removeItem(at: url)
        let stem = (note.audioFilename as NSString).deletingPathExtension
        if !stem.isEmpty {
            for suffix in ["-mic.caf", "-sys.caf", "-mic.clean.caf"] {
                try? FileManager.default.removeItem(at: Self.audioDirectory.appending(path: "\(stem)\(suffix)"))
            }
        }
    }

    func refreshFromCloud(force: Bool = false) async {
        #if os(iOS)
        scheduleReminderWrites()
        #endif
        if !force, case .synced(let date) = syncState,
           Date().timeIntervalSince(date) < 30 {
            return
        }
        if let refreshTask {
            await refreshTask.value
            return
        }

        syncState = .syncing
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            let localAudioDirectory = Self.audioDirectory
            let mayDownloadAudio = NetworkMonitor.shared.isCheap
            let snapshot = await Task.detached(priority: .utility) {
                VoiceNoteCloudFiles.readSnapshot(localAudioDirectory: localAudioDirectory,
                                                 includeAudio: mayDownloadAudio)
            }.value
            guard let snapshot else {
                self.syncState = .unavailable
                return
            }
            LegacyCloud.applyingFromCloud { self.apply(snapshot) }
            await self.resumePendingTranscriptions()
            let missingEpisodeIDs = (try? self.repository?.missingEpisodeIDs()) ?? []
            for episodeID in missingEpisodeIDs {
                _ = await TranscriptStore.shared.transcriptAsync(for: episodeID)
            }
            self.syncState = .synced(Date())

            #if os(iOS)
            let remoteIDs = Set(snapshot.notes.map(\.id))
            for id in self.allNoteIDs() where !remoteIDs.contains(id) && LegacyCloud.mayWrite(.personal) {
                guard let note = self.note(id) else { continue }
                let deletedAt = snapshot.tombstones[note.id]
                if deletedAt == nil || note.syncDate > deletedAt! {
                    self.upload(note)
                }
            }
            #endif
        }
        refreshTask = task
        await task.value
    }

    private func apply(_ snapshot: VoiceNoteCloudFiles.Snapshot) {
        let deleted = snapshot.tombstones.compactMap { id, date -> VoiceNote? in
            guard let local = note(id), local.syncDate <= date else { return nil }
            return local
        }
        let incoming = snapshot.notes.filter { remote in
            snapshot.tombstones[remote.id].map { remote.syncDate > $0 } ?? true
        }
        guard storeBatch(incoming, removing: deleted.map(\.id)) else { return }
        for note in deleted { removeAudio(of: note) }
        SyncReport.changed(VoiceNoteAdapter.type, incoming.map { $0.id.uuidString })
    }

    @discardableResult private func persist(_ note: VoiceNote) -> Bool {
        #if os(iOS)
        guard storeBatch([note], enqueueReminders: true) else { return false }
        scheduleReminderWrites()
        #else
        guard storeBatch([note]) else { return false }
        #endif
        upload(note)
        return true
    }

    func backfillContext(using transcript: Transcript) {
        let ids = previewNotes?.filter { $0.context?.episodeID == transcript.episodeID }.map(\.id)
            ?? ((try? repository?.ids(missingExcerptFor: transcript.episodeID)) ?? [])
        for id in ids {
            guard var note = note(id), var context = note.context,
                  context.transcriptExcerpt?.isEmpty != false, let timestamp = context.timestamp else { continue }
            let excerpt = transcript.excerpt(around: timestamp)
            guard !excerpt.isEmpty else { continue }
            context.transcriptExcerpt = excerpt
            note.context = context
            note.updatedAt = Date()
            persist(note)
            }
    }

    private func upload(_ note: VoiceNote) {
        SyncReport.changed(VoiceNoteAdapter.type, [note.id.uuidString])
        let audio = audioURL(for: note)
        let mayTransferAudio = NetworkMonitor.shared.isCheap
        Task.detached(priority: .utility) {
            VoiceNoteCloudFiles.write(note: note, localAudioURL: audio,
                                      includeAudio: mayTransferAudio)
        }
    }

    private func load() {
        do {
            repository = try NoteRepository(url: Self.audioDirectory.appending(path: "notes.sqlite"), legacyURL: storeURL)
            refreshCounts()
        } catch {
            saveIsUnsafe = true
            storageError = "Notes could not be opened. Existing data was preserved. \(error.localizedDescription)"
        }
    }

    private func refreshCounts() {
        let count = previewNotes?.count ?? ((try? repository?.count()) ?? 0)
        let archived = previewNotes?.filter { $0.archivedAt != nil }.count ?? ((try? repository?.count(archived: true)) ?? 0)
        if noteCount != count { noteCount = count }
        if archivedCount != archived { archivedCount = archived }
    }

    @discardableResult private func storeBatch(_ values: [VoiceNote], removing: [UUID] = [], enqueueReminders: Bool = false) -> Bool {
        guard !saveIsUnsafe else { return false }
        do {
            let changed: Bool
            if var preview = previewNotes {
                let before = preview
                preview.removeAll { removing.contains($0.id) }
                for value in values {
                    if let i = preview.firstIndex(where: { $0.id == value.id }) {
                        if !preview[i].isNewerForSync(than: value) { preview[i] = value }
                    } else { preview.append(value) }
                }
                preview.sort { $0.createdAt > $1.createdAt }
                changed = preview != before
                previewNotes = preview
            } else {
                guard let repository else { return false }
                changed = try repository.apply(values, removing: removing, enqueueReminders: enqueueReminders)
            }
            if changed {
                noteCache.removeAll(keepingCapacity: true)
                queryCache.invalidate()
                refreshCounts()
                revision &+= 1
            }
            if storageError != nil { storageError = nil }
            return true
        } catch {
            storageError = "Notes could not be saved. \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    private func takeNote(_ remote: VoiceNote) -> Bool {
        if let local = note(remote.id) {
            guard !local.isNewerForSync(than: remote) else { return false }
            if local == remote { return true }
        }
        return storeBatch([remote])
    }

    func removeCloudNote(_ id: UUID) {
        guard let note = note(id), storeBatch([], removing: [id]) else { return }
        removeAudio(of: note)
    }

    #if DEBUG
    func injectSampleForPreview() {
        let now = Date()
        previewNotes = [
            VoiceNote(
                id: UUID(uuidString: "99A5F6E1-9D7D-4D98-A8EA-610EF6E13B01")!,
                createdAt: now.addingTimeInterval(-1_800),
                updatedAt: now.addingTimeInterval(-1_790),
                audioFilename: "preview-watch.m4a",
                transcript: "The useful distinction is between making a decision reversible and pretending it has no cost.",
                kind: .podcastCapture,
                source: .watch,
                context: VoiceNote.Context(
                    episodeID: "preview-decision",
                    episodeTitle: "How leaders make reversible decisions",
                    podcastTitle: "The Knowledge Project",
                    timestamp: 2_147,
                    transcriptExcerpt: "A reversible decision should be made quickly, but somebody still has to own what happens next."),
                status: .transcribed),
            VoiceNote(
                id: UUID(uuidString: "99A5F6E1-9D7D-4D98-A8EA-610EF6E13B02")!,
                createdAt: now.addingTimeInterval(-86_400),
                updatedAt: now.addingTimeInterval(-86_390),
                audioFilename: "preview-phone.m4a",
                transcript: "Ask the team whether we can apply this to the calendar conflict model.",
                kind: .podcastCapture,
                source: .iPhone,
                context: VoiceNote.Context(
                    episodeID: "preview-calendar",
                    episodeTitle: "Coordination without more meetings",
                    podcastTitle: "Acquired",
                    timestamp: 3_905,
                    transcriptExcerpt: "The system should communicate constraints before it asks people to negotiate them."),
                status: .transcribed),
            VoiceNote(
                id: UUID(uuidString: "99A5F6E1-9D7D-4D98-A8EA-610EF6E13B03")!,
                createdAt: now.addingTimeInterval(-172_800),
                updatedAt: now.addingTimeInterval(-3_600),
                archivedAt: now.addingTimeInterval(-3_600),
                audioFilename: "preview-archived.m4a",
                transcript: "Done: moved the standup to Tuesdays like we discussed.",
                kind: .podcastCapture,
                source: .iPhone,
                status: .transcribed),
        ]
        noteCache.removeAll()
        queryCache.invalidate()
        refreshCounts()
        revision &+= 1
    }
    #endif
}

private enum VoiceNoteCloudFiles {
    struct Snapshot {
        var notes: [VoiceNote]
        var tombstones: [UUID: Date]
    }

    private static var root: URL? {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        guard !ProcessInfo.processInfo.arguments.contains("--stress-days") else { return nil }
        #endif
        guard AppCloud.mayUseCloud(arguments: ProcessInfo.processInfo.arguments, entitled: AppCloud.hasContainerEntitlement), LegacyCloud.mayRead(.personal), let container = FileManager.default.url(
            forUbiquityContainerIdentifier: AppCloud.containerID) else { return nil }
        let directory = container
            .appending(path: "Documents", directoryHint: .isDirectory)
            .appending(path: "VoiceNotes", directoryHint: .isDirectory)
        if LegacyCloud.mayWrite(.personal) {
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true)
        }
        return directory
    }

    static func write(note: VoiceNote, localAudioURL: URL?, includeAudio: Bool) {
        guard LegacyCloud.mayWrite(.personal), let root else { return }
        let stem = note.id.uuidString.lowercased()
        let audioURL = root.appending(path: stem).appendingPathExtension("m4a")
        let metadataURL = root.appending(path: stem).appendingPathExtension("json")
        let tombstoneURL = root.appending(path: stem).appendingPathExtension("deleted")

        do {
            if includeAudio, let localAudioURL,
               !FileManager.default.fileExists(atPath: audioURL.path(percentEncoded: false)),
               let audio = try? Data(contentsOf: localAudioURL) {
                try audio.write(to: audioURL, options: .atomic)
            }
            var portable = note
            portable.reminderID = nil
            let metadata = try JSONEncoder().encode(portable)
            try metadata.write(to: metadataURL, options: .atomic)
            try? FileManager.default.removeItem(at: tombstoneURL)
        } catch {
            PlaybackDiagnostics.shared.log("voice note: iCloud write failed", "\(error)")
        }
    }

    static func delete(id: UUID, at date: Date) {
        guard LegacyCloud.mayWrite(.personal), let root else { return }
        let stem = id.uuidString.lowercased()
        let tombstoneURL = root.appending(path: stem).appendingPathExtension("deleted")
        let metadataURL = root.appending(path: stem).appendingPathExtension("json")
        let audioURL = root.appending(path: stem).appendingPathExtension("m4a")
        do {
            try Data(String(date.timeIntervalSince1970).utf8)
                .write(to: tombstoneURL, options: .atomic)
            try? FileManager.default.removeItem(at: metadataURL)
            try? FileManager.default.removeItem(at: audioURL)
        } catch {
            PlaybackDiagnostics.shared.log("voice note: iCloud delete failed", "\(error)")
        }
    }

    static func readSnapshot(localAudioDirectory: URL, includeAudio: Bool) -> Snapshot? {
        guard let root else { return nil }
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]) else {
            return Snapshot(notes: [], tombstones: [:])
        }

        var tombstones: [UUID: Date] = [:]
        for file in files where file.pathExtension == "deleted" {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  let raw = String(data: data, encoding: .utf8),
                  let stamp = TimeInterval(raw) else { continue }
            tombstones[id] = Date(timeIntervalSince1970: stamp)
        }

        var notes: [VoiceNote] = []
        for file in files where file.pathExtension == "json" {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            guard let data = try? Data(contentsOf: file),
                  let note = try? JSONDecoder().decode(VoiceNote.self, from: data) else { continue }
            notes.append(note)

            guard includeAudio, !note.isWritten else { continue }
            let localAudio = localAudioDirectory.appending(path: note.audioFilename)
            guard !FileManager.default.fileExists(atPath: localAudio.path(percentEncoded: false)) else { continue }
            let cloudAudio = root
                .appending(path: note.id.uuidString.lowercased())
                .appendingPathExtension("m4a")
            try? FileManager.default.startDownloadingUbiquitousItem(at: cloudAudio)
            if let audio = try? Data(contentsOf: cloudAudio) {
                try? audio.write(to: localAudio, options: .atomic)
            }
        }
        return Snapshot(notes: notes, tombstones: tombstones)
    }
}

extension VoiceNoteStore: VoiceNoteSyncSource {
    var syncNotes: [VoiceNote] { notes }

    func syncAudioFile(_ note: VoiceNote) -> URL? {
        guard let url = audioURL(for: note), FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return url
    }

    func applySyncedNote(_ note: VoiceNote) -> Bool { takeNote(note) }

    func storeSyncedAudio(_ id: UUID, file: URL) {
        guard let note = notes.first(where: { $0.id == id }), let url = audioURL(for: note) else { return }
        try? FileManager.default.createDirectory(at: Self.audioDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.copyItem(at: file, to: url)
    }

    func removeSyncedNotes(_ ids: [UUID]) {
        for id in ids { removeCloudNote(id) }
    }
}
#endif
