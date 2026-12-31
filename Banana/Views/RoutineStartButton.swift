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
                    Image(systemName: "play.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, DS.Palette.accent)
                        .frame(width: 34, height: DS.Row.controlTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
