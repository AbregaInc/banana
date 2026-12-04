#if BANANA_MODULE_PODCASTS
import MusicKit
import SwiftUI
import Combine

@MainActor
final class MusicController: ObservableObject {
    @Published var authorization: MusicAuthorization.Status = MusicAuthorization.currentStatus
    @Published var hasSubscription = false
    @Published var isLoading = false
    @Published var errorMessage: String?

    @Published var playlists: [MusicWakeItem] = []
    @Published var albums: [MusicWakeItem] = []
    @Published var songs: [MusicWakeItem] = []

    var isAuthorized: Bool { authorization == .authorized }

    func syncAuthorization() async {
        let current = MusicAuthorization.currentStatus
        guard current != authorization else { return }
        authorization = current
        if isAuthorized {
            await refreshSubscription()
            await loadLibrary()
        }
    }

    init() {
        LaunchClock.mark("music.init")
    }

    private enum MusicError: LocalizedError {
        case notFound
        var errorDescription: String? { "That item could not be found in your Apple Music library." }
    }

    func requestAuthorization() async {
        authorization = await MusicAuthorization.request()
        if isAuthorized {
            await refreshSubscription()
            await loadLibrary()
        }
    }

    func refreshSubscription() async {
        do {
            let sub = try await MusicSubscription.current
            hasSubscription = sub.canPlayCatalogContent
        } catch {
            hasSubscription = false
        }
    }

    func loadLibrary() async {
        guard isAuthorized else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var playlistReq = MusicLibraryRequest<Playlist>()
            playlistReq.limit = 100
            let playlistItems = try await playlistReq.response().items
            playlists = playlistItems.map {
                MusicWakeItem(kind: .playlist, id: $0.id.rawValue, title: $0.name, subtitle: $0.curatorName)
            }

            var albumReq = MusicLibraryRequest<Album>()
            albumReq.limit = 100
            let albumItems = try await albumReq.response().items
            albums = albumItems.map {
                MusicWakeItem(kind: .album, id: $0.id.rawValue, title: $0.title, subtitle: $0.artistName)
            }

            var songReq = MusicLibraryRequest<Song>()
            songReq.limit = 100
            let songItems = try await songReq.response().items
            songs = songItems.map {
                MusicWakeItem(kind: .song, id: $0.id.rawValue, title: $0.title, subtitle: $0.artistName)
            }
        } catch {
            errorMessage = "Couldn't load your Apple Music library: \(error.localizedDescription)"
        }
    }

    #if os(iOS)
    private typealias WakePlayer = SystemMusicPlayer
    #else
    private typealias WakePlayer = ApplicationMusicPlayer
    #endif

    @Published private(set) var wakePlaying: MusicWakeItem?
    private var wakeStateWatch: AnyCancellable?
    private var lastWakeStart: Date?

    func playWake(_ item: MusicWakeItem) async {
        guard isAuthorized else {
            PlaybackDiagnostics.shared.log("WAKE MUSIC skipped", "MusicKit not authorized")
            return
        }
        if let started = lastWakeStart, Date().timeIntervalSince(started) < 30 * 60 {
            PlaybackDiagnostics.shared.log("WAKE MUSIC skipped", "already started \(Int(Date().timeIntervalSince(started)))s ago")
            return
        }
        let player = WakePlayer.shared
        do {
            var shuffled = false
            switch item.kind {
            case .song:
                guard let song = try await librarySong(id: item.id) else { throw MusicError.notFound }
                player.queue = WakePlayer.Queue(arrayLiteral: song)
            case .album:
                guard let album = try await libraryAlbum(id: item.id) else { throw MusicError.notFound }
                let full = try await album.with(.tracks)
                guard let first = full.tracks?.first else { throw MusicError.notFound }
                player.queue = WakePlayer.Queue(album: full, startingAt: first)
            case .playlist:
                guard let playlist = try await libraryPlaylist(id: item.id) else { throw MusicError.notFound }
                let full = try await playlist.with(.entries)
                guard let start = full.entries?.randomElement() else { throw MusicError.notFound }
                player.queue = WakePlayer.Queue(playlist: full, startingAt: start)
                shuffled = true
            }
            player.state.shuffleMode = shuffled ? .songs : .off
            try await player.play()
            lastWakeStart = Date()
            wakePlaying = item
            watchWakePlayback()
            PlaybackDiagnostics.shared.log("WAKE MUSIC playing", "\"\(PlaybackDiagnostics.personal(item.title))\"")
        } catch {
            PlaybackDiagnostics.shared.log("WAKE MUSIC FAILED", error.localizedDescription)
            errorMessage = "Couldn't play Apple Music: \(error.localizedDescription)"
        }
    }

    func stopWake() {
        WakePlayer.shared.pause()
        wakePlaying = nil
        wakeStateWatch = nil
        PlaybackDiagnostics.shared.log("WAKE MUSIC stopped", "by=user")
    }

    func reconcileWakeState() {
        guard wakePlaying != nil, WakePlayer.shared.state.playbackStatus != .playing else { return }
        wakePlaying = nil
        wakeStateWatch = nil
    }

    private func watchWakePlayback() {
        wakeStateWatch = WakePlayer.shared.state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.wakePlaying != nil else { return }
                switch WakePlayer.shared.state.playbackStatus {
                case .paused, .stopped, .interrupted:
                    self.wakePlaying = nil
                    self.wakeStateWatch = nil
                default:
                    break
                }
            }
    }

    private func libraryPlaylist(id: String) async throws -> Playlist? {
        var req = MusicLibraryRequest<Playlist>()
        req.limit = 100
        return try await req.response().items.first { $0.id.rawValue == id }
    }

    private func libraryAlbum(id: String) async throws -> Album? {
        var req = MusicLibraryRequest<Album>()
        req.limit = 100
        return try await req.response().items.first { $0.id.rawValue == id }
    }

    private func librarySong(id: String) async throws -> Song? {
        var req = MusicLibraryRequest<Song>()
        req.limit = 100
        return try await req.response().items.first { $0.id.rawValue == id }
    }
}
#endif
