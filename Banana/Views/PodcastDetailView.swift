#if BANANA_MODULE_PODCASTS
import SwiftUI
import Foundation

struct CellularDownload: Identifiable {
    let id = UUID()
    let episodes: [Episode]
    let podcast: Podcast
}

struct PodcastDetailView: View {
    @State private var cellularPrompt: CellularDownload?
    @State private var episodeInfo: Episode?
    @State private var showConfiguration = false
    let podcastID: UUID
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var skipPlans: SkipPlanService
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var voices = NarratorVoiceStore.shared

    @StateObject private var browser = PodcastEpisodeBrowser()
    @State private var includingListened = false
    @State private var retryPage = 0
    private var podcast: Podcast? { library.podcast(podcastID) }

    private static func orderKey(_ p: Podcast) -> String {
        "\(p.id)|\(p.direction.rawValue)|\(p.episodeRevision)"
    }

    var body: some View {

        let _ = RenderStats.note("PodcastDetailView")
        if let podcast {
            ScrollViewReader { scrollProxy in
            Group {
                #if os(macOS)
                macDetailContent(podcast)
                #else
                List {
                    Section {
                        header(podcast)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }

                    Section {
                        Picker("Episodes", selection: $includingListened) {
                            Text("Unplayed").tag(false)
                            Text("All episodes").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .accessibilityIdentifier("library.episodes.scope")
                    }

                    Section {
                        if browser.isLoading {
                            ProgressView("Loading episodes…")
                        } else if let error = browser.error {
                            Text("Episodes could not be loaded. \(error)").foregroundStyle(.secondary)
                            Button("Try again") { retryPage += 1 }
                        } else if browser.count == 0 {
                            Text(includingListened ? "No episodes yet" : "You're all caught up")
                                .foregroundStyle(.secondary)
                            if !includingListened {
                                Button("Show listened episodes") { includingListened = true }
                            }
                        }
                        ForEach(0..<browser.count, id: \.self) { index in
                            PodcastBrowserRow(browser: browser, index: index) { episode in
                                episodeListRow(episode, in: podcast)
                            }
                        }
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("--scroll-bottom") {
                            Color.clear.frame(height: 1)
                                .listRowBackground(Color.clear)
                                .id("episodes-end")
                        }
                        #endif
                    } header: {
                        Text(browser.isLoading ? "Episodes" : (includingListened ? "All episodes (\(browser.count))" : "Unplayed (\(browser.count))"))
                            .foregroundStyle(DS.Palette.quietText)
                            .accessibilityIdentifier("library.episodes.heading")
                    }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.top, DS.Space.s, for: .scrollContent)
                #endif
            }
            .transaction(value: browser.count) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .refreshable {
                await library.refresh(podcastID)
                if let updated = library.podcast(podcastID) { downloads.reconcile(updated) }
            }
            #if DEBUG
            .onAppear {
                guard ProcessInfo.processInfo.arguments.contains("--scroll-bottom") else { return }
                for delay in [1.5, 4.0, 7.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        scrollProxy.scrollTo("episodes-end", anchor: .bottom)
                    }
                }
            }
            #endif
            .task(id: "\(skipKey(podcast))|\(includingListened)|\(retryPage)") {
                await browser.configure(podcast: podcast, includingListened: includingListened, voiceOf: voices.lookup())
            }
            .onChange(of: podcast.completed) { _, _ in
                guard !includingListened else { return }
                Task { await browser.configure(podcast: podcast, includingListened: includingListened, voiceOf: voices.lookup()) }
            }
            .task(id: podcast.id) {
                let upcoming = await Task.detached(priority: .utility) { podcast.nextUnplayed(2) }.value
                guard !Task.isCancelled else { return }
                for episode in upcoming
                where downloads.localURL(for: episode.id) == nil {
                    skipPlans.prefetchDeclaredSlots(episode: episode, podcast: podcast)
                }
            }
            .alert("Download over cellular?", isPresented: .constant(cellularPrompt != nil),
                   presenting: cellularPrompt) { pending in
                Button("Download") {
                    downloads.downloadAll(pending.episodes, podcast: pending.podcast, allowCellular: true)
                    cellularPrompt = nil
                }
                Button("Wait for Wi-Fi", role: .cancel) {
                    downloads.downloadAll(pending.episodes, podcast: pending.podcast, allowCellular: false)
                    cellularPrompt = nil
                }
            } message: { pending in
                Text(cellularMessage(pending))
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $episodeInfo) { episode in
                EpisodeInfoSheet(episode: episode)
            }
            .sheet(isPresented: $showConfiguration) {
                configurationSheet(podcast)
            }
            }
        } else {
            ContentUnavailableView("Podcast unavailable", systemImage: "waveform.slash")
        }
    }

    #if os(macOS)
    private func macDetailContent(_ podcast: Podcast) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(podcast)
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 18)

                Divider()
                    .padding(.horizontal, 24)

                HStack(alignment: .center, spacing: 12) {
                    Text(browser.isLoading ? "Episodes" : "Episodes (\(browser.count))")
                        .font(.headline)
                        .accessibilityIdentifier("library.episodes.heading")
                    Spacer()
                    Picker("Episodes", selection: $includingListened) {
                        Text("Unplayed").tag(false)
                        Text("All episodes").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityIdentifier("library.episodes.scope")
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 8)

                if browser.isLoading {
                    ProgressView("Loading episodes…")
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                } else if let error = browser.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Episodes could not be loaded. \(error)")
                            .foregroundStyle(.secondary)
                        Button("Try again") { retryPage += 1 }
                            .buttonStyle(.secondary)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                } else if browser.count == 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(includingListened ? "No episodes yet" : "You're all caught up")
                            .foregroundStyle(.secondary)
                        if !includingListened {
                            Button("Show listened episodes") { includingListened = true }
                                .buttonStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<browser.count, id: \.self) { index in
                            PodcastBrowserRow(browser: browser, index: index) { episode in
                                episodeListRow(episode, in: podcast)
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 12)
                            }
                            if index + 1 < browser.count {
                                Divider()
                                    .padding(.horizontal, 24)
                            }
                        }
                    }
                }

                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--scroll-bottom") {
                    Color.clear.frame(height: 1)
                        .id("episodes-end")
                }
                #endif
            }
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    #endif

    @ViewBuilder private func episodeListRow(_ episode: Episode, in podcast: Podcast) -> some View {
        HStack(spacing: 8) {
            EpisodeRow(
                episode: episode,
                isCurrent: player.currentEpisode?.id == episode.id,
                isPlaying: player.isPlaying && player.currentEpisode?.id == episode.id,
                isCompleted: podcast.completed.contains(episode.id),
                progress: progressFraction(episode, in: podcast),
                isSkipped: false
            )
            .contentShape(Rectangle())
            .onTapGesture {
                if player.currentEpisode?.id == episode.id, !player.isPlaying {
                    player.setPlaying(true)
                } else {
                    player.play(episode, in: podcast)
                }
            }

            episodeMenu(episode, podcast: podcast)
        }
    }

    private func promptOrDownload(_ episodes: [Episode], podcast: Podcast) {
        guard !episodes.isEmpty else { return }
        if NetworkMonitor.shared.isCheap {
            downloads.downloadAll(episodes, podcast: podcast)
        } else {
            cellularPrompt = CellularDownload(episodes: episodes, podcast: podcast)
        }
    }

    private func cellularMessage(_ pending: CellularDownload) -> String {
        let minutes = pending.episodes.reduce(0.0) { $0 + ($1.duration ?? 0) } / 60
        let megabytes = Int(minutes.rounded())
        let what = pending.episodes.count == 1
            ? "This episode is about \(megabytes) MB"
            : "These \(pending.episodes.count) episodes are about \(megabytes) MB"
        return "You're not on Wi-Fi. \(what), and it will come out of your data plan. "
            + "Waiting will download them automatically when you're back on Wi-Fi."
    }

    private func header(_ podcast: Podcast) -> some View {
        let current = player.currentPodcastID == podcast.id && player.currentEpisode != nil
        let action = current ? (player.isPlaying ? "Pause" : "Resume") : "Play next"
        return HStack(alignment: .top, spacing: DS.Space.l) {
            Artwork(url: podcast.artworkURL, size: 112)
                .accessibilityIdentifier("podcast.artwork")
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(podcast.title).font(.title3.bold()).lineLimit(3)
                if let author = podcast.author {
                    Text(author).font(.subheadline).foregroundStyle(DS.Palette.quietText).lineLimit(2)
                }
                Spacer(minLength: DS.Space.s)
                HStack(spacing: DS.Space.s) {
                    Button {
                        if current { player.togglePlayPause() }
                        else { player.playNext(in: podcast) }
                    } label: {
                        ZStack {
                            Label("Play next", systemImage: "play.fill").opacity(current ? 0 : 1)
                            Label("Pause", systemImage: "pause.fill").opacity(current && player.isPlaying ? 1 : 0)
                            Label("Resume", systemImage: "play.fill").opacity(current && !player.isPlaying ? 1 : 0)
                        }
                        .accessibilityHidden(true)
                    }
                    .buttonStyle(.primary)
                    .accessibilityLabel(current ? action + " episode" : "Play next episode")
                    .accessibilityIdentifier("podcast.playback")

                    Button {
                        showConfiguration = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .tint(DS.Palette.quietText)
                    .accessibilityLabel("Podcast settings")
                    .accessibilityIdentifier("podcast.settings.button")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        }
        .padding(.vertical, DS.Space.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("podcast.header")
    }

    private func configurationSheet(_ podcast: Podcast) -> some View {
        NavigationStack {
            Form {
                Section("Playback") {
                    Picker("Direction", selection: directionBinding(podcast)) {
                        ForEach(PlayDirection.allCases) { direction in
                            Text(direction.label).tag(direction)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(podcast.direction.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("Speed", selection: speedBinding(podcast)) {
                        ForEach(PlayerController.speedOptions, id: \.self) { rate in
                            Text(speedLabel(rate)).tag(rate)
                        }
                    }
                    .tint(.secondary)

                    Picker("Skip opening", selection: autoSkipBinding(podcast)) {
                        ForEach(Self.autoSkipPresets, id: \.self) { seconds in
                            Text(autoSkipLabel(seconds)).tag(seconds)
                        }
                    }
                    .tint(.secondary)
                    .accessibilityIdentifier("podcast.settings.autoSkip")
                }

                adSkippingSection(podcast)
                narratorsSection(podcast)
                voiceFilterSection(podcast)

                Section {
                    Picker("Auto-download", selection: downloadRuleBinding(podcast)) {
                        ForEach(DownloadRule.presets, id: \.self) { rule in
                            Text(rule.label).tag(rule)
                        }
                    }
                    .tint(.secondary)
                    Toggle(isOn: syncBinding(podcast)) {
                        Label("Sync to Apple Watch", systemImage: "applewatch")
                    }
                    if podcast.syncToWatch {
                        Picker("Watch quality", selection: watchQualityBinding(podcast)) {
                            Text("Use default").tag(WatchAudioQuality?.none)
                            ForEach(WatchAudioQuality.allCases) { quality in
                                Text(quality.label).tag(WatchAudioQuality?.some(quality))
                            }
                        }
                        .tint(.secondary)
                    }
                } header: {
                    Text("Downloads")
                } footer: {
                    Text(Self.playedDownloadsRule(on: DeviceRole.current))
                }
            }
            .editingFormStyle()
            .navigationTitle("Podcast settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                SheetClose { showConfiguration = false }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 390)
        #endif
    }

    @ViewBuilder
    private func narratorsSection(_ podcast: Podcast) -> some View {
        let roster = NarratorCredit.roster(for: podcast.episodes.map(\.summary))
        if roster.count > 1 {
            Section {
                ForEach(roster, id: \.name) { entry in
                    Toggle(isOn: narratorBinding(podcast, entry.name)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name)
                            Text(narratorDetail(name: entry.name, episodes: entry.episodes))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("podcast.narrator.\(entry.name)")
                    if !podcast.mutedVoiceGenders.isEmpty {
                        Picker("Voice", selection: voiceOverrideBinding(entry.name)) {
                            Text("Not judged").tag(VoiceGender?.none)
                            ForEach(VoiceGender.allCases, id: \.rawValue) { gender in
                                Text(gender.label).tag(VoiceGender?.some(gender))
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("podcast.narratorVoice.\(entry.name)")
                    }
                }
            } header: {
                Text("Narrators")
            }
        }
    }

    @ViewBuilder
    private func voiceFilterSection(_ podcast: Podcast) -> some View {
        Section {
            ForEach(VoiceGender.allCases, id: \.rawValue) { gender in
                Toggle(isOn: voiceBinding(podcast, gender)) {
                    Text("Skip \(gender.label.lowercased())-sounding narration")
                }
                .accessibilityIdentifier("podcast.voice.\(gender.rawValue)")
            }
        } header: {
            Text("Narrator voice")
        }
    }

    private func narratorDetail(name: String, episodes: Int) -> String {
        let count = "\(episodes) episode\(episodes == 1 ? "" : "s")"
        if let corrected = voices.override(forNarrator: name) {
            return "\(count) · \(corrected.label), set by you"
        }
        guard let reading = voices.reading(forNarrator: name) else { return count }
        return "\(count) · sounds \(reading.gender.label.lowercased()) (\(Int(reading.confidence * 100))%)"
    }

    private func voiceOverrideBinding(_ name: String) -> Binding<VoiceGender?> {
        Binding(
            get: { voices.override(forNarrator: name) ?? voices.gender(forNarrator: name) },
            set: {
                voices.setOverride($0, forNarrator: name)
                applyFilter(podcastID)
            }
        )
    }

    private func voiceBinding(_ podcast: Podcast, _ gender: VoiceGender) -> Binding<Bool> {
        Binding(
            get: { podcast.mutedVoiceGenders.contains(gender) },
            set: {
                library.setVoiceGenderMuted($0, gender: gender, for: podcast.id)
                applyFilter(podcast.id)
            }
        )
    }

    private func narratorBinding(_ podcast: Podcast, _ name: String) -> Binding<Bool> {
        Binding(
            get: { !podcast.mutedNarrators.contains(name) },
            set: {
                library.setNarratorMuted(!$0, narrator: name, for: podcast.id)
                applyFilter(podcast.id)
            }
        )
    }

    private func applyFilter(_ podcastID: UUID) {
        if let updated = library.podcast(podcastID) { downloads.reconcile(updated) }
    }

    private func skipKey(_ podcast: Podcast) -> String {
        "\(Self.orderKey(podcast))|\(podcast.mutedNarrators.sorted().joined(separator: ","))|"
            + "\(podcast.mutedVoiceGenders.map(\.rawValue).sorted().joined(separator: ","))|\(voices.revision)"
    }

    @ViewBuilder
    private func adSkippingSection(_ podcast: Podcast) -> some View {
        let retired = skipPlans.retiredDetectors(forShow: podcast.id)
        Section("Ad skipping") {
            Picker("Skip ads", selection: adSkipBinding(podcast)) {
                Text("Use default").tag(Bool?.none)
                Text("Always").tag(Bool?.some(true))
                Text("Never").tag(Bool?.some(false))
            }
            .tint(.secondary)
            .accessibilityIdentifier("podcast.settings.adSkip")
            Text(Self.adSkipDetail(podcast.skipsAdsAutomatically,
                                   globalDefault: settings.automaticAdSkip))
                .font(.caption)
                .foregroundStyle(.secondary)

            if !retired.isEmpty {
                ForEach(retired, id: \.rawValue) { source in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(Self.retiredTitle(source), systemImage: "hand.raised")
                        Text(Self.retiredDetail(source))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Banana stopped these on this show after you rewound back into what they skipped. Everything else it finds here still skips as normal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func adSkipBinding(_ podcast: Podcast) -> Binding<Bool?> {
        Binding(
            get: { podcast.skipsAdsAutomatically },
            set: { library.setAutomaticAdSkip($0, for: podcast.id) }
        )
    }

    private static func adSkipDetail(_ choice: Bool?, globalDefault: Bool) -> String {
        switch choice {
        case .some(true):
            return "Ads, promos and repeated openings are skipped on this show, even if you turn skipping off everywhere else."
        case .some(false):
            return "Nothing is skipped on this show. Your fixed opening skip above still applies."
        case .none:
            return globalDefault
                ? "Following your setting in Settings → Podcasts, which is currently on."
                : "Following your setting in Settings → Podcasts, which is currently off."
        }
    }

    private static func retiredTitle(_ source: SkipSource) -> String {
        switch source {
        case .declaredByHost:     return "Declared ad breaks"
        case .encoderSeam:        return "Stitched ad breaks"
        case .repeatedBoilerplate: return "Repeated boilerplate"
        case .taglineBoundary:    return "Show opening"
        case .silenceExtension:   return "Opening music"
        case .sponsorRead:        return "Host-read sponsors"
        }
    }

    private static func retiredDetail(_ source: SkipSource) -> String {
        switch source {
        case .declaredByHost:     return "Breaks the host's own server marks in the file."
        case .encoderSeam:        return "Breaks found from where the ad was spliced into the audio."
        case .repeatedBoilerplate: return "Wording this show repeats word-for-word every episode."
        case .taglineBoundary:    return "The show's usual opening line."
        case .silenceExtension:   return "The music bed after the opening line."
        case .sponsorRead:        return "Sponsor messages the host reads aloud."
        }
    }

    private static let autoSkipPresets = [0, 15, 30, 45, 60, 90, 120, 180, 300]

    private func autoSkipBinding(_ podcast: Podcast) -> Binding<Int> {
        Binding(
            get: { podcast.autoSkipSeconds },
            set: { library.setAutoSkipSeconds($0, for: podcast.id) }
        )
    }

    private func autoSkipLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: return "Off"
        case 60: return "1 minute"
        case 90: return "1½ minutes"
        case 120: return "2 minutes"
        case 180: return "3 minutes"
        case 300: return "5 minutes"
        default: return "\(seconds) seconds"
        }
    }

    private func watchQualityBinding(_ podcast: Podcast) -> Binding<WatchAudioQuality?> {
        Binding(
            get: { podcast.watchAudioQuality },
            set: { library.setWatchAudioQuality($0, for: podcast.id) }
        )
    }

    private func directionBinding(_ podcast: Podcast) -> Binding<PlayDirection> {
        Binding(
            get: { podcast.direction },
            set: { library.setDirection($0, for: podcast.id) }
        )
    }

    private func speedBinding(_ podcast: Podcast) -> Binding<Double> {
        Binding(
            get: { podcast.speed },
            set: { newValue in
                library.setSpeed(newValue, for: podcast.id)
                if player.currentPodcastID == podcast.id { player.setSpeed(newValue) }
            }
        )
    }

    private func speedLabel(_ rate: Double) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : "\(String(format: "%g", rate))×"
    }

    private func downloadRuleBinding(_ podcast: Podcast) -> Binding<DownloadRule> {
        Binding(
            get: { podcast.downloadRule },
            set: { rule in
                library.setDownloadRule(rule, for: podcast.id)
                if let updated = library.podcast(podcast.id) { downloads.reconcile(updated) }
            }
        )
    }

    private func syncBinding(_ podcast: Podcast) -> Binding<Bool> {
        Binding(
            get: { podcast.syncToWatch },
            set: { on in
                library.setSyncToWatch(on, for: podcast.id)
                if on { downloads.backfillWatch() }
            }
        )
    }

    @ViewBuilder private func episodeMenu(_ episode: Episode, podcast: Podcast) -> some View {
        let state = downloads.state(episode.id)
        Group {
            if state == DownloadManager.State.none || state == .failed {
                Menu {
                    episodeMenuItems(episode, podcast: podcast, state: state)
                } label: {
                    menuLabel(state, episodeID: episode.id)
                } primaryAction: {
                    requestDownload(episode, podcast: podcast)
                }
                .accessibilityLabel("Download")
            } else {
                Menu {
                    episodeMenuItems(episode, podcast: podcast, state: state)
                } label: {
                    menuLabel(state, episodeID: episode.id)
                }
                .accessibilityLabel(state == .downloaded ? "Downloaded episode actions" : "Episode actions")
            }
        }
        .tint(.secondary)
        .menuIndicator(.hidden)
    }

    private func requestDownload(_ episode: Episode, podcast: Podcast) {
        if NetworkMonitor.shared.isCheap {
            downloads.download(episode, podcast: podcast)
        } else {
            cellularPrompt = CellularDownload(episodes: [episode], podcast: podcast)
        }
    }

    @ViewBuilder private func episodeMenuItems(_ episode: Episode, podcast: Podcast,
                                               state: DownloadManager.State) -> some View {
        let played = podcast.completed.contains(episode.id)
        Button { episodeInfo = episode } label: {
            Label("Episode info", systemImage: "info.circle")
        }
        Divider()
        switch state {
        case .downloaded:
            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.delete(episode.id) }
        case .waitingForWiFi:
            Button("Download Now", systemImage: "antenna.radiowaves.left.and.right") {
                if NetworkMonitor.shared.isCheap {
                    downloads.download(episode, podcast: podcast, allowCellular: true)
                } else {
                    cellularPrompt = CellularDownload(episodes: [episode], podcast: podcast)
                }
            }
            Button("Cancel Download", systemImage: "xmark.circle") { downloads.cancel(episode.id) }
        case .downloading:
            Button("Cancel Download", systemImage: "xmark.circle") { downloads.cancel(episode.id) }
        default:
            Button("Download", systemImage: "arrow.down.circle") { requestDownload(episode, podcast: podcast) }
        }
        Button("Download All Older", systemImage: "arrow.down.circle") {
            bulkEpisodes(relativeTo: episode, podcast: podcast, older: true) { promptOrDownload($0, podcast: podcast) }
        }
        Button("Download All Newer", systemImage: "arrow.up.circle") {
            bulkEpisodes(relativeTo: episode, podcast: podcast, older: false) { promptOrDownload($0, podcast: podcast) }
        }

        Divider()

        if played {
            Button("Mark as Unplayed", systemImage: "circle") { library.markUnplayed(podcastID: podcast.id, episodeID: episode.id) }
        } else {
            Button("Mark as Played", systemImage: "checkmark.circle") { markPlayed([episode.id], in: podcast) }
        }
        Menu("Mark older…", systemImage: "chevron.down") {
            Button("Played") { bulkEpisodes(relativeTo: episode, podcast: podcast, older: true) { markPlayed($0.map(\.id), in: podcast) } }
            Button("Unplayed") { bulkEpisodes(relativeTo: episode, podcast: podcast, older: true) { library.markUnplayed(podcastID: podcast.id, episodeIDs: $0.map(\.id)) } }
        }
        Menu("Mark newer…", systemImage: "chevron.up") {
            Button("Played") { bulkEpisodes(relativeTo: episode, podcast: podcast, older: false) { markPlayed($0.map(\.id), in: podcast) } }
            Button("Unplayed") { bulkEpisodes(relativeTo: episode, podcast: podcast, older: false) { library.markUnplayed(podcastID: podcast.id, episodeIDs: $0.map(\.id)) } }
        }
    }

    private func bulkEpisodes(relativeTo episode: Episode, podcast: Podcast, older: Bool,
                              perform: @escaping @MainActor ([Episode]) -> Void) {
        Task {
            let values = await Task.detached(priority: .userInitiated) {
                let date = episode.pubDate ?? .distantPast
                return podcast.episodes.filter {
                    older ? ($0.pubDate ?? .distantPast) < date : ($0.pubDate ?? .distantPast) > date
                }
            }.value
            perform(values)
        }
    }

    static func playedDownloadsRule(on device: DeviceRole) -> String {
        let from = device.isHub ? "this iPhone and your Watch" : "this \(device.name)"
        let watch = device.isHub ? "" : " Your iPhone sends a synced show\u{2019}s episodes to your Watch."
        return "When an episode is played \u{2014} finished, or marked played \u{2014} its download is removed from \(from), even one you downloaded yourself. Marking one played offers Undo for a few seconds, and the file stays until it closes.\(watch)"
    }

    private func markPlayed(_ ids: [String], in podcast: Podcast) {
        let unplayed = ids.filter { !podcast.completed.contains($0) }
        guard !unplayed.isEmpty else { return }
        let positions = Dictionary(uniqueKeysWithValues: Set(unplayed).compactMap { id in
            podcast.positions[id].map { (id, $0) }
        })
        let removing = unplayed.filter { downloads.isDownloaded($0) }.count
        library.markCompleted(podcastID: podcast.id, episodeIDs: unplayed)
        let what = unplayed.count == 1 ? "Marked played" : "Marked \(unplayed.count) episodes played"
        let files = switch removing {
        case 0: ""
        case 1: " \u{00B7} download removed"
        default: " \u{00B7} \(removing) downloads removed"
        }
        let library = library
        let podcastID = podcast.id
        Task {
            await ToastCenter.shared.offerUndo(what + files) {
                library.markUnplayed(podcastID: podcastID, episodeIDs: unplayed, restoring: positions)
                return nil
            }
        }
    }

    @ViewBuilder private func menuLabel(_ state: DownloadManager.State, episodeID: String) -> some View {
        switch state {
        case .downloading:
            DownloadRing(episodeID: episodeID, ticker: downloads.progressTicker)
        case .downloaded:
            let badge = DS.FilledControl(DS.Palette.success)
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 20, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(badge.foreground, badge.background)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        case .waitingForWiFi:
            labelIcon("wifi.exclamationmark", .secondary)
        default:
            labelIcon("arrow.down.circle", .secondary)
        }
    }

    private func labelIcon<S: ShapeStyle>(_ name: String, _ style: S) -> some View {
        Image(systemName: name).font(.system(size: 20, weight: .regular)).foregroundStyle(style)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func progressFraction(_ episode: Episode, in podcast: Podcast) -> Double? {
        guard let pos = podcast.positions[episode.id], let dur = episode.duration, dur > 0 else { return nil }
        return min(1, pos / dur)
    }
}

private struct EpisodeInfoSheet: View {
    let episode: Episode
    @Environment(\.dismiss) private var dismiss
    @State private var credits: EpisodeCredits?
    @State private var summary: AttributedString?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(episode.title).font(.headline)
                    if let date = episode.pubDate {
                        LabeledContent("Published", value: date.formatted(.dateTime.month().day().year()))
                    }
                    if let duration = episode.duration {
                        LabeledContent("Duration", value: durationLabel(duration))
                    }
                }

                if let credits, !credits.isEmpty {
                    Section("People") {
                        if let host = credits.host { LabeledContent("Host", value: host) }
                        if !credits.narrators.isEmpty {
                            ForEach(credits.narrators) { narrator in
                                LabeledContent(narrator.role == .primary ? "Primary narrator" : "Narrator", value: narrator.name)
                            }
                        }
                        if !credits.guests.isEmpty { LabeledContent("Guests", value: credits.guests.joined(separator: ", ")) }
                    }
                }

                if let summary {
                    Section("Episode notes") {
                        Text(summary)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Episode info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetClose { dismiss() } }
        }
        .task {
            let html = episode.summary ?? ""
            summary = await Task.detached(priority: .userInitiated) { ShowNotes.attributed(html) }.value
            credits = await TranscriptCoordinator.shared.credits(for: episode)
        }
    }

    private func durationLabel(_ seconds: Double) -> String {
        let minutes = Int(seconds) / 60
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

private struct DownloadRing: View {
    let episodeID: String
    @ObservedObject var ticker: DownloadManager.ProgressTicker

    var body: some View {
        let fraction = ticker.fractions[episodeID] ?? 0
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle().trim(from: 0, to: max(0.03, fraction))
                .stroke(DS.Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.2), value: fraction)
        }
        .frame(width: 20, height: 20).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct EpisodeRow: View {
    let episode: Episode
    let isCurrent: Bool
    let isPlaying: Bool
    let isCompleted: Bool
    let progress: Double?
    var isSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if let date = episode.pubDate {
                Text(EpisodeRowText.dateLine(date))
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
            }
            Text(episode.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .foregroundStyle(isCompleted || isSkipped ? .secondary : .primary)
            if isSkipped {
                Label("Skipped by your narrator filter", systemImage: "speaker.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            capsule
                .padding(.top, DS.Space.hair)
        }
        .padding(.vertical, DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("podcast.episode.\(episode.id)")
    }

    private var capsule: some View {
        let text = EpisodeRowText.capsule(duration: episode.duration, progress: progress, completed: isCompleted)
        let started = (progress ?? 0) > 0.01 && (progress ?? 0) < 0.99 && !isCompleted
        let tint: Color = isCurrent ? DS.Palette.accent : .secondary
        return HStack(spacing: DS.Space.s - 2) {
            if let glyph {
                Image(systemName: glyph)
                    .font(.system(size: 10, weight: .bold))
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            }
            if started, let progress {
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(DS.Tint.strong))
                    Capsule().fill(tint).frame(width: 28 * progress)
                }
                .frame(width: 28, height: 3)
            }
            if let text {
                Text(text)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.xs)
        .background(tint.opacity(isCurrent ? DS.Tint.soft : DS.Tint.subtle), in: Capsule())
    }

    private var glyph: String? {
        if isPlaying { return "waveform" }
        if isCompleted { return nil }
        return "play.fill"
    }
}

private struct PodcastBrowserRow<Content: View>: View {
    @ObservedObject var browser: PodcastEpisodeBrowser
    let index: Int
    @ViewBuilder let content: (Episode) -> Content

    var body: some View {
        VStack(alignment: .leading) {
            if let episode = browser.episode(at: index) {
                content(episode)
            } else {
                ProgressView("Loading episode…")
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            }
        }
        .task { await browser.reveal(index) }
    }
}
#endif
