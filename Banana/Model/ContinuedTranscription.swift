#if BANANA_MODULE_PODCASTS
#if os(iOS)
import Foundation
import BackgroundTasks

@available(iOS 26, *)
@MainActor
enum ContinuedTranscription {

    private static let prefix = "com.boris.banana.transcribe"

    private static let mapKey = "continuedTranscriptionJobs"
    private static var jobs: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: mapKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: mapKey) }
    }

    private static var registered: Set<String> = []

    @discardableResult
    static func start(_ episode: Episode) -> Bool {
        let id = "\(prefix).\(UUID().uuidString)"
        guard !registered.contains(id) else { return false }

        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false); return
            }
            let worker = Task { @MainActor in await run(task) }
            task.expirationHandler = {
                worker.cancel()
                Log.wake.notice("continued transcription: expired by the system")
            }
        }
        guard ok else {
            Log.wake.error("continued transcription: registration rejected for \(id, privacy: .public)")
            return false
        }
        registered.insert(id)

        var map = jobs
        map[id] = episode.id
        jobs = map

        let request = BGContinuedProcessingTaskRequest(identifier: id,
                                                       title: "Transcribing",
                                                       subtitle: episode.title)
        request.strategy = .queue

        do {
            try BGTaskScheduler.shared.submit(request)
            Log.wake.notice("continued transcription: submitted \(id, privacy: .public)")
            return true
        } catch {
            map[id] = nil
            jobs = map
            Log.wake.error("continued transcription: submit failed — \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func run(_ task: BGContinuedProcessingTask) async {
        #if DEBUG
        print("[continued] handler launched — \(task.identifier)"); fflush(stdout)
        #endif

        defer {
            task.expirationHandler = nil
            var map = jobs
            map[task.identifier] = nil
            jobs = map
            registered.remove(task.identifier)
        }

        let progress = task.progress
        progress.totalUnitCount = 10_000
        progress.completedUnitCount = 0

        let library = WakeCoordinator.shared.library
        await library.whenLoaded()
        guard let episodeID = jobs[task.identifier],
              let episode = library.podcasts.lazy.compactMap({ $0.episode(episodeID) }).first else {
            Log.wake.error("continued transcription: no episode for \(task.identifier, privacy: .public)")
            task.setTaskCompleted(success: false)
            return
        }

        let coordinator = TranscriptCoordinator.shared

        let ticker = Task { @MainActor in
            var floor: Int64 = 0
            var shownMinutes = -1
            while !Task.isCancelled {
                var real: Int64 = 0
                if case .working(let fraction) = coordinator.status(for: episode.id) {
                    real = Int64(fraction * 10_000)
                }
                if real <= floor, floor < 100 { floor += 1 }
                progress.completedUnitCount = max(real, floor)

                if let eta = coordinator.eta(for: episode.id), eta > 5 {
                    let minutes = Int((eta / 60).rounded())
                    if minutes != shownMinutes {
                        shownMinutes = minutes
                        task.updateTitle("Transcribing",
                                         subtitle: "\(minutes) min left · \(episode.title)")
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { ticker.cancel() }

        let transcript = await coordinator.ensureTranscript(for: episode, keepAwake: false)
        ticker.cancel()

        #if DEBUG
        print("[continued] finished — words: \(transcript?.words.count ?? 0), expired: \(Task.isCancelled)")
        fflush(stdout)
        #endif

        if let transcript {
            progress.completedUnitCount = progress.totalUnitCount
            Log.wake.notice("continued transcription: done — \(transcript.words.count) words")
            task.setTaskCompleted(success: true)
        } else {
            task.setTaskCompleted(success: false)
        }
    }
}
#endif
#endif
