#if DEBUG
import Foundation
import SwiftUI

enum CPUVerification {

    static func runIfRequested() {
        if ProcessInfo.processInfo.arguments.contains("--perf-selftest") {
            Thread.detachNewThread {
                let until = Date().addingTimeInterval(12)
                var x = 0.0
                while Date() < until { x += sqrt(Double.random(in: 1...2)) }
                print("[cpu] selftest burn done (\(x))")
            }
        }
        #if BANANA_MODULE_PODCASTS
        guard ProcessInfo.processInfo.arguments.contains("--verify-cpu") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            start()
        }
        #endif
    }

    #if BANANA_MODULE_PODCASTS

    @MainActor
    private static func start() {
        let library = WakeCoordinator.shared.library
        let player = WakeCoordinator.shared.player
        let downloads = WakeCoordinator.shared.downloads

        guard let podcast = library.podcasts.max(by: { $0.episodeCount < $1.episodeCount }),
              let episode = podcast.episodes.first else {
            print("[cpu] EMPTY LIBRARY — seed podcasts.json into the container first")
            return
        }
        let total = library.podcasts.reduce(0) { $0 + $1.episodeCount }
        print("[cpu] library: \(library.podcasts.count) podcasts, \(total) episodes")

        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--cpu-audio"), i + 1 < args.count {
            let src = URL(fileURLWithPath: args[i + 1])
            if downloads.debugRegisterDownload(episodeID: episode.id, file: src) != nil {
                print("[cpu] registered a local file for \"\(episode.title)\"")
            }
        }
        player.play(episode, in: podcast)
        print("[cpu] PLAYING — measure the process now")
    }
    #endif
}
#endif
