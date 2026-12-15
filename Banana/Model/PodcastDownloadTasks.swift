#if BANANA_MODULE_PODCASTS
import Foundation
import os

@MainActor
final class PodcastDownloadTasks {
    private var active: [String: URLSessionTask] = [:]
    private let retired = NSHashTable<URLSessionTask>(options: [.weakMemory, .objectPointerPersonality])
    private nonisolated let percentages = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Int]())

    var count: Int { active.count }

    func start(_ task: URLSessionDownloadTask, episodeID: String, podcastID: UUID) {
        if active[episodeID] != nil { cancel(episodeID) }
        task.taskDescription = "\(podcastID.uuidString)|\(episodeID)"
        active[episodeID] = task
    }

    @discardableResult
    func cancel(_ episodeID: String) -> Bool {
        guard let task = active.removeValue(forKey: episodeID) else { return false }
        retired.add(task)
        task.cancel()
        return true
    }

    private func owner(of task: URLSessionTask) -> (episodeID: String, podcastID: UUID)? {
        guard !retired.contains(task), let description = task.taskDescription,
              let separator = description.firstIndex(of: "|"),
              let podcastID = UUID(uuidString: String(description[..<separator])) else { return nil }
        let episodeID = String(description[description.index(after: separator)...])
        guard !episodeID.isEmpty else { return nil }
        if let current = active[episodeID], current !== task {
            retired.add(task)
            return nil
        }
        return (episodeID, podcastID)
    }

    func adopt(_ task: URLSessionDownloadTask) -> String? {
        guard task.state == .running || task.state == .suspended,
              let episodeID = owner(of: task)?.episodeID else { return nil }
        active[episodeID] = task
        return episodeID
    }

    func complete(_ task: URLSessionTask) -> (episodeID: String, podcastID: UUID)? {
        guard let owner = owner(of: task) else { return nil }
        retired.add(task)
        active[owner.episodeID] = nil
        return owner
    }

    nonisolated func progress(_ task: URLSessionTask, written: Int64, expected: Int64) -> Double? {
        let fraction = expected > 0 ? min(1, max(0, Double(written) / Double(expected))) : 0
        let percent = Int(fraction * 100)
        let id = ObjectIdentifier(task)
        return percentages.withLock { latest in
            guard latest[id] != percent else { return nil }
            latest[id] = percent
            return fraction
        }
    }

    nonisolated func endProgress(_ task: URLSessionTask) {
        percentages.withLock { $0[ObjectIdentifier(task)] = nil }
    }
}
#endif
