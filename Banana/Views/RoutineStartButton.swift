#if BANANA_MODULE_PODCASTS
import SwiftUI

struct RoutineStartButton: View {
    let routine: Routine
    var compact = false
    var onStart: (() -> Void)? = nil
    @EnvironmentObject private var library: PodcastLibrary
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var music: MusicController

    var body: some View {
        let summary = RoutineStart.summary(of: routine, library: library)
        if compact {
            if summary != nil {
                Button(action: start) {
                    Image(systemName: "play.circle.fill").font(.title2)
                }
                .iconButton()
                .tint(DS.Palette.accent)
                .accessibilityLabel("Start \(routine.name)")
                .help(summary ?? "")
            }
        } else if let summary {
            Button(action: start) {
                Label {
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text("Start now")
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                } icon: {
                    Image(systemName: "play.fill")
                }
            }
            .accessibilityIdentifier("cueSheet.start")
        } else {
            Label(RoutineWording.nothingToPlay, systemImage: "speaker.slash")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func start() {
        RoutineStart.start(routine, library: library, player: player, music: music)
        ToastCenter.shared.notify("Started \(routine.name)")
        onStart?()
    }
}
#endif
