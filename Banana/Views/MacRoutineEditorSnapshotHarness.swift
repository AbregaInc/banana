#if DEBUG && os(macOS)
import AppKit
import Darwin
import SwiftUI

@MainActor
struct MacRoutineEditorSnapshotHarness: View {
    @EnvironmentObject private var routines: RoutineStore
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var library: PodcastLibrary
    #endif
    @EnvironmentObject private var smart: SmartScheduleStore

    let outputURL: URL
    @State private var didCapture = false
    @State private var showingEditor = false

    private var sample: Routine {
        Routine(
            name: "Sleep",
            icon: "moon.zzz.fill",
            color: .indigo,
            triggerKind: .manual,
            autonomy: .manual,
            sourceLabel: "Get Sleepy: Sleep meditation and stories",
            musicItem: MusicWakeItem(
                kind: .playlist,
                id: "snapshot",
                title: "Get Sleepy: Sleep meditation and stories",
                subtitle: nil
            ),
            sleepTimerMinutes: 45,
            group: .evening
        )
    }

    private var editor: some View {
        RoutineEditorView(draft: sample, isNew: false)
            .environmentObject(routines)
            #if BANANA_MODULE_PODCASTS
            .environmentObject(library)
            #endif
            .environmentObject(smart)
            .frame(width: 500, height: 620)
            .background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(.dark)
    }

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .frame(minWidth: 900, minHeight: 700)
            .sheet(isPresented: $showingEditor) {
                editor
            }
            .onAppear {
                showingEditor = true
            }
            .task {
                guard !didCapture else { return }
                didCapture = true
                try? await Task.sleep(for: .milliseconds(1_000))
                guard let window = NSApp.windows.first(where: {
                          $0.isVisible && $0.sheetParent != nil
                      }) ?? NSApp.keyWindow,
                      let contentView = window.contentView,
                      let view = contentView.superview ?? window.contentView,
                      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    fputs("routine editor snapshot failed\n", stderr)
                    NSApp.terminate(nil)
                    return
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    fputs("routine editor snapshot encoding failed\n", stderr)
                    NSApp.terminate(nil)
                    return
                }
                do {
                    try png.write(to: outputURL, options: .atomic)
                    fputs("routine editor snapshot: \(outputURL.path(percentEncoded: false))\n", stderr)
                } catch {
                    fputs("routine editor snapshot write failed: \(error)\n", stderr)
                }
                exit(EXIT_SUCCESS)
            }
    }
}
#endif
