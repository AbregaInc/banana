#if BANANA_MODULE_PODCASTS
import SwiftUI

struct PodcastsView: View {
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var wake: WakeStore
    private var downloads: DownloadManager { WakeCoordinator.shared.downloads }
    @State private var showingAdd = false
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var toasts = ToastCenter.shared
    private var shows: [Podcast] {
        PendingRemovals.visible(library.podcasts, id: { DeleteUndo.hidingID(podcast: $0.id) }, hiding: toasts.hiddenIDs)
    }
    @Environment(\.layoutClass) private var layoutClass

    var body: some View {

        let _ = RenderStats.note("PodcastsView")
        Group {
            #if os(macOS)
            NavigationStack { wideLayout }
            #else
            GeometryReader { geometry in
                if LayoutClass(width: geometry.size.width) == .regular {
                    wideLayout
                } else {
                    NavigationStack(path: $shell.state.library) {
                        podcastList(wide: false)
                            .navigationDestination(for: UUID.self) { PodcastDetailView(podcastID: $0) }
                    }
                }
            }
            #endif
        }
            .onAdd(.podcast) { _ in showingAdd = true }
            .sheet(isPresented: $showingAdd) {
                AddPodcastSheet()
            }
            .alert(
                "Podcast",
                isPresented: Binding(
                    get: { library.errorMessage != nil },
                    set: { if !$0 { library.errorMessage = nil } }
                ),
                actions: { Button("OK", role: .cancel) { library.errorMessage = nil } },
                message: { Text(library.errorMessage ?? "") }
            )
        .task {
            downloads.startPeerSharing()
            let kept = ShellState.pruned(shell.state.library, known: Set(library.podcasts.map(\.id)))
            if kept != shell.state.library { shell.state.library = kept }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--library-detail"),
               let firstPodcastID = library.podcasts.first?.id {
                shell.state.library = [firstPodcastID]
            }
            #endif
        }
    }

    private var selectionBinding: Binding<UUID?> {
        Binding(get: { shell.state.library.last }, set: { shell.state.library = $0.map { [$0] } ?? [] })
    }

    @ViewBuilder private var wideLayout: some View {
        if shows.isEmpty {
            #if os(macOS)
            podcastList(wide: true)
            #else
            NavigationStack { podcastList(wide: true) }
            #endif
        } else {
            libraryColumns
        }
    }

    private var libraryColumns: some View {
        WorkspaceColumns {
            podcastList(wide: true)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 400)
                .environment(\.shellFieldInDetail, true)
        } detail: {
            NavigationStack {
                Group {
                    if let id = shell.state.library.last, library.podcast(id) != nil {
                        PodcastDetailView(podcastID: id)
                            .id(id)
                    } else {
                        ContentUnavailableView("Select a podcast", systemImage: "headphones")
                    }
                }
                .shellDetailToolbar()
            }
        }
    }

    private func podcastList(wide: Bool) -> some View {
            Group {
                if shows.isEmpty {
                    emptyState
                } else if layoutClass == .regular {
                    showGrid(wide: wide)
                } else {
                    List(selection: wide ? selectionBinding : nil) {
                        ForEach(shows) { podcast in
                            Group {
                                if wide {
                                    PodcastRow(podcast: podcast, isWake: wake.isWakePodcast(podcast.id))
                                        .tag(podcast.id)
                                } else {
                                    NavigationLink(value: podcast.id) {
                                        PodcastRow(podcast: podcast, isWake: wake.isWakePodcast(podcast.id))
                                    }
                                }
                            }
                            .contextMenu {
                                Button("Unsubscribe", systemImage: "trash", role: .destructive) { unsubscribe(podcast.id) }
                            }
                        }
                        .onDelete { indexSet in
                            for id in indexSet.map({ shows[$0].id }) { unsubscribe(id) }
                        }
                    }
                    .listStyle(.plain)
                    .shellBottomBarClearance()
                    .tint(.gray)
                    .accessibilityIdentifier("library.list")
                    .refreshable {
                        await downloads.refreshFeedsAndReconcile(force: true)
                    }
                }
            }
            .pageNavigationTitle("Library")
            .shellPageTitle("Library")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ReviewToolbarItem(section: .library)
                #if os(iOS)
                ToolbarItem(placement: .automatic) { MoreMenu() }
                #endif
            }
            .addButton(identifier: "library.add") { showingAdd = true }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No podcasts yet", systemImage: "waveform")
        } description: {
            Text("Search for any show by name.")
        } actions: {
            Button("Add podcast") { showingAdd = true }
                .buttonStyle(AppButtonStyle(kind: .primary))
        }
    }
}

extension PodcastsView {
    func showGrid(wide: Bool) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: DS.Space.xl, alignment: .top)],
                      alignment: .leading, spacing: DS.Space.xl) {
                ForEach(shows) { podcast in
                    Group {
                        if wide {
                            Button {
                                selectionBinding.wrappedValue = podcast.id
                            } label: {
                                PodcastCard(podcast: podcast, isWake: wake.isWakePodcast(podcast.id))
                            }
                            .overlay {
                                if shell.state.library.last == podcast.id {
                                    RoundedRectangle(cornerRadius: DS.Radius.chip)
                                        .stroke(DS.Palette.accent, lineWidth: 2)
                                        .padding(-DS.Space.xs)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityAddTraits(shell.state.library.last == podcast.id ? .isSelected : [])
                        } else {
                            NavigationLink(value: podcast.id) {
                                PodcastCard(podcast: podcast, isWake: wake.isWakePodcast(podcast.id))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { unsubscribe(podcast.id) } label: {
                            Label("Unsubscribe", systemImage: "trash")
                        }
                    }
                    .accessibilityIdentifier("library.card")
                }
            }
            .padding(DS.Space.xl)
        }
        .shellBottomBarClearance()
        .refreshable { await downloads.refreshFeedsAndReconcile(force: true) }
    }

    func unsubscribe(_ id: UUID) {
        guard let podcast = library.podcast(id) else { return }
        let library = library, wake = wake, downloads = downloads
        DeleteUndo.podcast(podcast) {
            if let podcast = library.podcast(id) { downloads.removeAllDownloads(for: podcast) }
            wake.clearIfPodcast(id)
            library.remove(id)
        }
    }
}

struct PodcastCard: View {
    let podcast: Podcast
    let isWake: Bool

    @State private var unplayed = 0
    private struct CountsKey: Hashable {
        let episodes: String
        let completed: Set<String>
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Artwork(url: podcast.artworkURL, size: 150, fallbackSeed: podcast.title)
                .overlay(alignment: .topTrailing) {
                    if unplayed > 0 {
                        Text("\(unplayed)")
                            .font(.footnote.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.hair)
                            .background(Color.primary, in: Capsule())
                            .foregroundStyle(.background)
                            .padding(DS.Space.s)
                    }
                }
            HStack(spacing: DS.Space.xs) {
                Text(podcast.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if isWake { Image(systemName: "alarm.fill").font(.caption).foregroundStyle(DS.Palette.accent) }
            }
            if let author = podcast.author {
                Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: 150, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: CountsKey(episodes: podcast.episodeRevision, completed: podcast.completed)) {
            let podcast = podcast
            let completed = podcast.completed
            let count = await Task.detached(priority: .utility) {
                podcast.episodeIDs().subtracting(completed).count
            }.value
            guard !Task.isCancelled else { return }
            if unplayed != count { unplayed = count }
        }
    }
}

struct PodcastRow: View {
    @EnvironmentObject var downloads: DownloadManager
    let podcast: Podcast
    let isWake: Bool

    @State private var unplayed = 0
    @State private var downloaded = 0
    private struct CountsKey: Hashable {
        let episodes: String
        let completed: Set<String>
        let downloads: Int
    }

    private var subtitle: String {
        let count = podcast.episodeCount == 1 ? "1 episode" : "\(podcast.episodeCount) episodes"
        guard let latest = podcast.latestEpisodeDate else { return count }
        return "\(count) · Updated \(latest.formatted(.relative(presentation: .named)))"
    }

    private var detailLine: Text {
        let base = Text(subtitle)
        guard downloaded > 0 else { return base }
        let icon = Text("\(Image(systemName: "arrow.down.circle.fill"))").foregroundStyle(DS.Palette.success)
        let count = Text(" \(downloaded)").foregroundStyle(.primary)
        return Text("\(base) \u{00B7} \(icon)\(count)")
    }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Artwork(url: podcast.artworkURL, size: 56, fallbackSeed: podcast.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(podcast.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if let author = podcast.author {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                detailLine
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer()
            if isWake {
                Image(systemName: "alarm.fill").foregroundStyle(DS.Palette.accent)
            }
            if unplayed > 0 {
                Text("\(unplayed)")
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, DS.Space.s).padding(.vertical, DS.Space.hair)
                    .background(.quaternary, in: Capsule())
                    .foregroundStyle(.primary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("library.podcast.\(podcast.id.uuidString)")
        .task(id: CountsKey(episodes: podcast.episodeRevision, completed: podcast.completed,
                           downloads: downloads.catalogRevision)) {
            let downloadedIDs = downloads.downloadedEpisodeIDs
            let completed = podcast.completed
            let counts = await Task.detached(priority: .utility) {
                let ids = podcast.episodeIDs()
                return (ids.subtracting(completed).count, ids.intersection(downloadedIDs).count)
            }.value
            guard !Task.isCancelled else { return }
            if unplayed != counts.0 { unplayed = counts.0 }
            if downloaded != counts.1 { downloaded = counts.1 }
        }
    }
}

struct AddPodcastSheet: View {
    var initialQuery = ""
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var wake: WakeStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var model = AddPodcastModel()

    static let sleepSuggestions = [
        "Nothing Much Happens", "Get Sleepy", "Sleep With Me",
        "Boring Books for Bedtime", "Slow Radio", "LibriVox Audiobooks",
    ]

    var body: some View {
        NavigationStack {
            List {
                if let error = model.subscriptionError {
                    Section {
                        subscriptionErrorBanner(error)
                            .listRowInsets(EdgeInsets(top: DS.Space.s, leading: DS.Space.l, bottom: DS.Space.s, trailing: DS.Space.l))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                if model.looksLikeURL {
                    Section {
                        Button { subscribe(to: model.query) } label: {
                            Label("Add feed directly", systemImage: "link")
                        }
                        .tint(DS.Palette.accent)
                        .disabled(model.isSubscribing)
                    } footer: {
                        Text(model.query)
                    }
                }
                if model.query.isEmpty && model.results.isEmpty {
                    Section {
                        ForEach(Self.sleepSuggestions, id: \.self) { name in
                            Button { model.query = name } label: {
                                Label(name, systemImage: "moon.stars.fill")
                            }
                            .tint(.indigo)
                        }
                    } header: {
                        Text("Sleep stories")
                    } footer: {
                        Text("Free calming feeds — tap to search and add.")
                    }
                }
                ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                    Button { subscribe(to: result.feedURL.absoluteString) } label: {
                        resultRow(result).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSubscribing)
                    .listRowSeparator(index == 0 && !model.looksLikeURL && model.subscriptionError == nil ? .hidden : .automatic, edges: .top)
                }
            }
            .listStyle(.plain)
            .overlay { statusOverlay }
            .navigationTitle("Add podcast")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $model.query, prompt: "Search podcasts, or paste an RSS URL")
            .onChange(of: model.query) { _, newValue in model.handleQueryChange(newValue) }
            .onAppear { if model.query.isEmpty && !initialQuery.isEmpty { model.query = initialQuery } }
            .onDisappear { model.cancel() }
            .toolbar {
                SheetCancel { dismiss() }
            }
            .interactiveDismissDisabled(model.isSubscribing)
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    private func subscriptionErrorBanner(_ error: AddPodcastModel.SubscriptionError) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Palette.danger)
                    .accessibilityHidden(true)
                Text(error.message)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Space.s) {
                if error.retryURL != nil {
                    Button("Retry") { retrySubscribe() }
                        .buttonStyle(AppButtonStyle(kind: .primary, size: .small, fill: DS.Palette.danger))
                        .disabled(model.isSubscribing)
                        .accessibilityIdentifier("addPodcast.subscriptionError.retry")
                }
                Button("Dismiss") { model.dismissSubscriptionError() }
                    .buttonStyle(.secondarySmall)
                    .disabled(model.isSubscribing)
                    .accessibilityIdentifier("addPodcast.subscriptionError.dismiss")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.m)
        .background(
            DS.Palette.danger.opacity(DS.Tint.subtle),
            in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.Palette.danger.opacity(DS.Tint.soft), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("addPodcast.subscriptionError")
    }

    private func resultRow(_ result: PodcastSearchResult) -> some View {
        HStack(spacing: 12) {
            Artwork(url: result.artworkURL, size: 52, fallbackSeed: result.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                if !result.author.isEmpty {
                    Text(result.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: "plus.circle.fill").foregroundStyle(DS.Palette.accent)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var statusOverlay: some View {
        if model.isSubscribing {
            VStack(spacing: 10) {
                ProgressView()
                Text("Subscribing…").font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            switch model.searchState {
            case .idle, .debouncing, .loaded:
                EmptyView()
            case .searching:
                ProgressView()
            case .empty:
                ContentUnavailableView.search(text: model.query)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn\u{2019}t search podcasts", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { model.retrySearch() }
                        .accessibilityIdentifier("addPodcast.search.retry")
                }
            }
        }
    }

    private func subscribe(to feedURL: String) {
        Task {
            let newID = await model.subscribe(to: feedURL) { url in
                try await library.subscribe(to: url)
            }
            if let newID {
                if wake.source == nil { wake.setPodcast(newID) }
                dismiss()
            }
        }
    }

    private func retrySubscribe() {
        Task {
            let newID = await model.retrySubscription { url in
                try await library.subscribe(to: url)
            }
            if let newID {
                if wake.source == nil { wake.setPodcast(newID) }
                dismiss()
            }
        }
    }
}

struct Artwork: View {
    let url: URL?
    var size: CGFloat
    var fallbackSeed: String?
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    init(url: URL?, size: CGFloat, fallbackSeed: String? = nil) {
        self.url = url
        self.size = size
        self.fallbackSeed = fallbackSeed
        _image = State(initialValue: url.flatMap {
            ImageCache.shared.memoryImage(
                for: $0,
                targetPixelSize: size * Self.initialDisplayScale)
        })
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let fallbackSeed, !fallbackSeed.isEmpty {
                fallbackArtwork(for: fallbackSeed)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "waveform").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: DS.artworkRadius(for: size), style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.artworkRadius(for: size), style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
        .task(id: "\(url?.absoluteString ?? "none")|\(displayScale)") {
            guard let url else { image = nil; return }
            let targetPixels = size * displayScale
            if let hit = ImageCache.shared.memoryImage(
                for: url,
                targetPixelSize: targetPixels) {
                image = hit
            } else {
                image = await ImageCache.shared.image(
                    for: url,
                    targetPixelSize: targetPixels)
            }
        }
    }

    private func fallbackArtwork(for seed: String) -> some View {
        let colors: [Color] = [.orange, .indigo, .teal, .pink, .blue, .purple]
        let scalarSum = seed.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        let color = colors[scalarSum % colors.count]
        let initials = seed.split(separator: " ").prefix(2).compactMap(\.first)
        return ZStack {
            color.opacity(0.82)
            Text(String(initials))
                .font(.system(size: max(12, size * 0.30), weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private static var initialDisplayScale: CGFloat {
        #if os(iOS)
        return 3
        #else
        return 2
        #endif
    }
}
#endif
