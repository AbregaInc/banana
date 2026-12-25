import XCTest

final class NarratorVoiceFilterTests: XCTestCase {

    private func show(mutedNames: Set<String> = [], mutedVoices: Set<VoiceGender> = [],
                      episodes: [Episode] = []) -> Podcast {
        var podcast = Podcast(feedURL: URL(string: "https://example.com/feed")!, title: "Sleepy")
        podcast.mutedNarrators = mutedNames
        podcast.mutedVoiceGenders = mutedVoices
        podcast.episodes = episodes
        return podcast
    }

    private func episode(_ id: String, summary: String?) -> Episode {
        var ep = Episode(id: id, title: id, audioURL: URL(string: "https://example.com/\(id).mp3")!)
        ep.summary = summary
        return ep
    }

    func testAnUncreditedEpisodeIsFilteredByItsVoice() {
        let ep = episode("a", summary: "A gentle walk through the woods.")
        let podcast = show(mutedVoices: [.female], episodes: [ep])
        XCTAssertTrue(podcast.isMuted(ep, voice: .female))
        XCTAssertFalse(podcast.isMuted(ep, voice: .male))
    }

    func testAVoiceFilterAppliesToANarratorNeverSeenBefore() {
        let ep = episode("new", summary: "Tonight's story.")
        let podcast = show(mutedVoices: [.female], episodes: [ep])
        XCTAssertTrue(podcast.isMuted(ep, voice: .female),
                      "no per-narrator setup should be required")
    }

    func testACreditedEpisodeIsFilteredByItsNarratorsVoice() {
        let ep = episode("credited", summary: "Narrator: Elizabeth Grace 🇬🇧")
        let podcast = show(mutedNames: [], mutedVoices: [.male], episodes: [ep])
        XCTAssertTrue(podcast.isMuted(ep, voice: .male),
                      "muting a gender has to reach credited narrators or it does nothing on Get Sleepy")
        XCTAssertFalse(podcast.isMuted(ep, voice: .female))
    }

    func testACreditedNameStillFiltersWhenMutedByName() {
        let ep = episode("credited", summary: "Narrator: Thomas Jones 🇬🇧")
        let podcast = show(mutedNames: ["Thomas Jones"], episodes: [ep])
        XCTAssertTrue(podcast.isMuted(ep, voice: nil))
    }

    func testNoReadingMeansNoFiltering() {
        let ep = episode("unknown", summary: "A story with no credit.")
        let podcast = show(mutedVoices: [.female, .male], episodes: [ep])
        XCTAssertFalse(podcast.isMuted(ep, voice: nil))
    }

    func testNextUnplayedSkipsMutedVoices() {
        let keep = episode("keep", summary: "No credit here.")
        let drop = episode("drop", summary: "No credit here either.")
        var podcast = show(mutedVoices: [.female], episodes: [drop, keep])
        podcast.direction = .oldestFirst
        let readings: [String: VoiceGender] = ["drop": .female, "keep": .male]
        let next = podcast.nextUnplayed(5) { episodeID, _ in readings[episodeID] }
        XCTAssertEqual(next.map(\.id), ["keep"])
    }

    func testTurningTheFilterOffOffersEverythingAgain() {
        let ep = episode("a", summary: "No credit.")
        let podcast = show(mutedVoices: [], episodes: [ep])
        XCTAssertFalse(podcast.isMuted(ep, voice: .female))
    }

    func testAGenderMuteAppliesToACreditedNarrator() {
        let podcast = show(mutedVoices: [.female],
                           episodes: [episode("a", summary: "Narrator: Nicola Chapman")])
        let episode = podcast.episodes[0]
        XCTAssertTrue(podcast.isMuted(episode, voice: .female),
                      "a credited narrator must still be filtered by gender")
        XCTAssertFalse(podcast.isMuted(episode, voice: .male))
    }

    func testAnExplicitNameMuteStillWins() {
        let podcast = show(mutedNames: ["Nicola Chapman"],
                           episodes: [episode("a", summary: "Narrator: Nicola Chapman")])
        XCTAssertTrue(podcast.isMuted(podcast.episodes[0], voice: .male))
    }

    func testANarratorWithNoVerdictYetIsNotMuted() {
        let podcast = show(mutedVoices: [.female],
                           episodes: [episode("a", summary: "Narrator: Someone New")])
        XCTAssertFalse(podcast.isMuted(podcast.episodes[0], voice: nil))
    }

    func testOneVerdictCoversEveryEpisodeByThatNarrator() {
        let podcast = show(mutedVoices: [.female], episodes: [
            episode("a", summary: "Narrator: Nicola Chapman"),
            episode("b", summary: "Narrator: Nicola Chapman"),
            episode("c", summary: "Narrator: Ben Bowden"),
        ])
        let roster = podcast.narratorRoster
        let remaining = podcast.nextUnplayed(10) { _, narrator in
            narrator == NarratorCredit.canonical("Nicola Chapman", among: roster) ? .female : .male
        }
        XCTAssertEqual(remaining.count, 1, "both of hers drop out, his stays")
    }
}

@MainActor
final class NarratorVoiceOverrideTests: XCTestCase {

    private func store() -> NarratorVoiceStore {
        NarratorVoiceStore(directory: FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory))
    }

    private let judged = NarratorVoiceStore.Reading(
        gender: .male, confidence: 0.95, windowsUsed: 3, decidedAt: Date())

    func testACorrectionBeatsTheClassifier() {
        let store = self.store()
        store.record(judged, for: "ep-1", narrator: "Elizabeth Grace")
        XCTAssertEqual(store.gender(forNarrator: "Elizabeth Grace"), VoiceGender.male)

        store.setOverride(.female, forNarrator: "Elizabeth Grace")
        XCTAssertEqual(store.gender(forNarrator: "Elizabeth Grace"), VoiceGender.female,
                       "the listener's answer wins over a confident wrong guess")
    }

    func testALaterVerdictCannotOverwriteACorrection() {
        let store = self.store()
        store.setOverride(.female, forNarrator: "Elizabeth Grace")
        store.record(judged, for: "ep-2", narrator: "Elizabeth Grace")
        XCTAssertEqual(store.gender(forNarrator: "Elizabeth Grace"), VoiceGender.female)
    }

    func testACorrectionCanBeCleared() {
        let store = self.store()
        store.record(judged, for: "ep-1", narrator: "Elizabeth Grace")
        store.setOverride(.female, forNarrator: "Elizabeth Grace")
        store.setOverride(nil, forNarrator: "Elizabeth Grace")
        XCTAssertEqual(store.gender(forNarrator: "Elizabeth Grace"), VoiceGender.male,
                       "clearing falls back to what was judged, not to nothing")
    }

    func testNamesMatchRegardlessOfCasingOrSpacing() {
        let store = self.store()
        store.setOverride(.female, forNarrator: "Elizabeth Grace")
        XCTAssertEqual(store.gender(forNarrator: "  elizabeth grace "), VoiceGender.female)
    }

    func testAVerdictReachesEveryEpisodeByThatNarrator() {
        let store = self.store()
        store.record(judged, for: "ep-1", narrator: "Ben Bowden")
        XCTAssertEqual(store.voice(episodeID: "never-heard-of-it", narrator: "Ben Bowden"), VoiceGender.male)
    }

    func testAnUncreditedEpisodeUsesItsOwnReading() {
        let store = self.store()
        store.record(judged, for: "ep-1")
        XCTAssertEqual(store.voice(episodeID: "ep-1", narrator: nil), VoiceGender.male)
        XCTAssertNil(store.voice(episodeID: "ep-2", narrator: nil))
    }
}

final class NarratorFilterPlaybackTests: XCTestCase {
    private func episode(_ id: String, day: Int, narrator: String?) -> Episode {
        var ep = Episode(id: id, title: id, audioURL: URL(string: "https://example.com/\(id).mp3")!)
        ep.summary = narrator.map { "A story. Narrator: \($0) Writer: Someone" } ?? "A story."
        ep.pubDate = Date(timeIntervalSince1970: Double(day) * 86_400)
        return ep
    }

    private func show(_ episodes: [Episode], mutedNames: Set<String> = [], mutedVoices: Set<VoiceGender> = []) -> Podcast {
        var podcast = Podcast(feedURL: URL(string: "https://example.com/feed")!, title: "Sleepy")
        podcast.episodes = episodes
        podcast.direction = .oldestFirst
        podcast.mutedNarrators = mutedNames
        podcast.mutedVoiceGenders = mutedVoices
        return podcast
    }

    private let voices: [String: VoiceGender] = ["Chloe de Burgh": .female, "Thomas Jones": .male]
    private var lookup: (String, String?) -> VoiceGender? { { _, narrator in narrator.flatMap { self.voices[$0] } } }

    func testNextEpisodeSkipsAMutedVoice() {
        let podcast = show([episode("her", day: 1, narrator: "Chloe de Burgh"),
                            episode("him", day: 2, narrator: "Thomas Jones")], mutedVoices: [.female])
        XCTAssertEqual(podcast.nextEpisode(voiceOf: lookup)?.id, "him")
    }

    func testTheEpisodeInProgressIsSkippedToo() {
        var podcast = show([episode("her", day: 1, narrator: "Chloe de Burgh"),
                            episode("him", day: 2, narrator: "Thomas Jones")], mutedVoices: [.female])
        podcast.currentEpisodeID = "her"
        XCTAssertEqual(podcast.nextEpisode(voiceOf: lookup)?.id, "him")
    }

    func testWithoutAFilterNothingIsSkipped() {
        let podcast = show([episode("her", day: 1, narrator: "Chloe de Burgh"),
                            episode("him", day: 2, narrator: "Thomas Jones")])
        XCTAssertEqual(podcast.nextEpisode(voiceOf: lookup)?.id, "her")
        XCTAssertFalse(podcast.hasVoiceFilter)
    }

    func testANameMuteIgnoresCapitals() {
        let podcast = show([episode("a", day: 1, narrator: "Chloe de Burgh")], mutedNames: ["Chloe De Burgh"])
        XCTAssertTrue(podcast.isSkipped(podcast.episodes[0], roster: podcast.narratorRoster, voiceOf: { _, _ in nil }))
    }

    func testSpellingsThatDifferOnlyInCapitalsAreOnePerson() {
        let roster: Set<String> = ["Chloe De Burgh", "Chloe de Burgh", "Thomas Jones"]
        XCTAssertEqual(NarratorCredit.canonical("Chloe", among: roster), "Chloe De Burgh")
        XCTAssertEqual(NarratorCredit.canonical("chloe de burgh", among: roster), "Chloe De Burgh")
    }
}
