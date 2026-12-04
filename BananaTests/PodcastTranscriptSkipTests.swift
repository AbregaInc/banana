import XCTest

final class PodcastTranscriptSkipTests: XCTestCase {

    private let show = UUID()

    private func words(_ text: String, from start: TimeInterval = 0,
                       cadence: TimeInterval = 0.4) -> [SpokenWord] {
        var out: [SpokenWord] = []
        var t = start
        for token in text.split(separator: " ") {
            out.append(SpokenWord(text: String(token), start: t, end: t + cadence))
            t += cadence
        }
        return out
    }

    private let titleSponsorControl = """
        though, is sponsorship, commercial, and brand. The Formula One team. Yeah, I was going to \
        say, the commercial and brand, this is sort of where their lifestyle stuff is the fashion, \
        but really the interesting bit here is sponsorship. Formula One for them is a profit \
        generating center that is also the single best marketing dollars they could ever spend. \
        Yes. Thank you, Liberty Media, and their stewardship of Formula One. Like overnight in the \
        last 10 years, Formula One went from just a marketing spend for Ferrari, two, the best \
        marketing activity they do, and a real meaningful profit center. Yep, I mean, the HP deal \
        alone, the title sponsor of the team is
        """

    private let subjectIsTheBrandControl = """
        mean, it's astonishing calling back to our F1 episode. Ferrari is the most popular F1 team \
        in the world. By a large margin. And hasn't really won much since Michael Schumacher. \
        Yeah, and sells the most expensive cars that the vast, vast majority of their fans will \
        never be able to buy. absolutely exclusionary. I bet a lot of fans of the Mercedes racing \
        team, one way or another, can find a way to buy a Mercedes. Almost none of the fans of \
        Ferrari can find a way to buy a Ferrari. All right, you just pulled
        """

    private let wovenAdWithoutTheScript = """
        or worse. The feature ships, everyone moves on, and you never really close the loop. So \
        listeners, if you haven't guessed by now, Statzig is one of our sponsors this episode. \
        This problem that we are describing gets way harder when AI is involved. LLMs are \
        nondeterministic, meaning that the same prompt doesn't always produce the same output, and \
        small changes to a user flow or a prompt can have surprisingly large downstream effects.
        """

    private let scriptedHandoff = """
        But before we tell that story, now is a great time to thank our presenting partner, J.P. \
        Morgan. Yes. And today, listeners, we are going
        """

    private let handoffPayoff = """
        accelerator platform, go to jpmorgan.com slash acquired or contact your JP Morgan rep and \
        tell them that Ben and
        """

    private let otherHandoffs = [
        "now is a great time to thank our longtime friend of the show, service now. Yes, it is.",
        "now is a great time to thank one of our favorite partners, Versell. So for 20 years,",
        "now is a great time to tell you about one of our favorite companies, Statzig. Yes. So listeners,",
    ]

    private func slateLearnedFromAnEarlierEpisode() -> PodcastSponsorSlate {
        var slate = PodcastSponsorSlate(podcastID: show)
        slate.learn(episodeID: "earlier", words: words(scriptedHandoff))
        for (i, handoff) in otherHandoffs.enumerated() {
            slate.learn(episodeID: "earlier-\(i)", words: words(handoff))
        }
        return slate
    }

    func testSlateIsLearnedFromTheHandoffPositionOnly() {
        let slate = slateLearnedFromAnEarlierEpisode()
        XCTAssertEqual(slate.sponsors.map(\.name),
                       ["J.P. Morgan", "service now", "Versell", "Statzig"])
    }

    func testTitleSponsorDiscussionIsNotCut() {
        let slate = slateLearnedFromAnEarlierEpisode()
        XCTAssertTrue(titleSponsorControl.lowercased().contains("sponsor"))
        XCTAssertEqual(slate.spans(in: words(titleSponsorControl), episodeID: "this"), [])
    }

    func testASponsorThatIsAlsoTheEpisodesSubjectIsNotCut() {
        var slate = PodcastSponsorSlate(podcastID: show)
        slate.learn(episodeID: "earlier",
                    words: words("now is a great time to thank our presenting partner, Ferrari. Yes."))
        XCTAssertEqual(slate.sponsors.map(\.name), ["Ferrari"])

        let spans = slate.spans(in: words(subjectIsTheBrandControl), episodeID: "this")
        XCTAssertEqual(spans, [], "the brand is said seven times; without the script it is the subject, not an ad")
    }

    func testSponsorNamedWithoutTheScriptedHandoffIsLeftAlone() {
        let slate = slateLearnedFromAnEarlierEpisode()
        XCTAssertTrue(wovenAdWithoutTheScript.contains("sponsors"))
        XCTAssertEqual(slate.spans(in: words(wovenAdWithoutTheScript), episodeID: "this"), [])
    }

    func testHandoffWithAnUnknownBrandIsLeftAlone() {
        var slate = PodcastSponsorSlate(podcastID: show)
        slate.learn(episodeID: "earlier", words: words(scriptedHandoff))

        let unknown = words("now is a great time to thank our presenting partner, Northwind Analytics. Yes. And today,")
        XCTAssertEqual(slate.spans(in: unknown, episodeID: "this"), [])
    }

    func testBothHalvesTogetherCutTheReadAndNameTheSponsor() {
        let slate = slateLearnedFromAnEarlierEpisode()
        let episode = words(scriptedHandoff + " " + handoffPayoff)

        let spans = slate.spans(in: episode, episodeID: "this")
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.source, .sponsorRead)
        XCTAssertEqual(spans.first?.kind, .hostReadAd)
        XCTAssertEqual(spans.first?.confidence, .automatic)
        XCTAssertEqual(spans.first?.sponsor, "J.P. Morgan")

        XCTAssertEqual(spans.first?.start ?? -1, episode[6].start, accuracy: 0.001)
        XCTAssertLessThan(spans.first?.end ?? .greatestFiniteMagnitude, episode.last!.end)
    }

    func testAnEpisodeCannotCorroborateItself() {
        var slate = PodcastSponsorSlate(podcastID: show)
        let episode = words(scriptedHandoff + " " + handoffPayoff)
        slate.learn(episodeID: "this", words: episode)

        XCTAssertEqual(slate.sponsors.map(\.name), ["J.P. Morgan"])
        XCTAssertEqual(slate.spans(in: episode, episodeID: "this"), [])
    }

    func testBrandFoldingAbsorbsTheRecognisersMishearings() {
        XCTAssertEqual(PodcastSponsorSlate.folded("Vercel"), PodcastSponsorSlate.folded("Versell"))
        XCTAssertEqual(PodcastSponsorSlate.folded("Statsig"), PodcastSponsorSlate.folded("Statzig"))
        XCTAssertEqual(PodcastSponsorSlate.folded("ServiceNow"), PodcastSponsorSlate.folded("service now"))
        XCTAssertNotEqual(PodcastSponsorSlate.folded("Vercel"), PodcastSponsorSlate.folded("Statsig"))
        XCTAssertNotEqual(PodcastSponsorSlate.folded("Vercel"), PodcastSponsorSlate.folded("Ferrari"))
    }

    func testRetiringOneSponsorLeavesTheRestOfTheSlate() {
        var slate = slateLearnedFromAnEarlierEpisode()
        slate.retire(sponsorNamed: "Vercel")

        XCTAssertEqual(slate.sponsors.map(\.name), ["J.P. Morgan", "service now", "Statzig"])
        XCTAssertEqual(slate.spans(in: words(otherHandoffs[1] + " Versell is fast."), episodeID: "this"), [])
    }

    func testCorruptSlateEntryDropsThatSponsorAndNotTheShow() {
        var library = PodcastSponsorLibrary()
        library.learn(podcastID: show, episodeID: "earlier", words: words(scriptedHandoff))
        let encoded = try! JSONEncoder().encode(library)

        let restored = try! JSONDecoder().decode(PodcastSponsorLibrary.self, from: encoded)
        XCTAssertEqual(restored[show].sponsors.map(\.name), ["J.P. Morgan"])

        let damaged = Data(#"{"slates":{"\#(show.uuidString)":{"podcastID":"not-a-uuid"}}}"#.utf8)
        XCTAssertEqual((try? JSONDecoder().decode(PodcastSponsorLibrary.self, from: damaged))?.slates.count, 0)
    }

    private func corpus(learning openings: [String]) -> PodcastBoilerplateCorpus {
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        for (i, text) in openings.enumerated() { corpus.learn(episodeID: "e\(i)", words: words(text)) }
        return corpus
    }

    func testASevenWordRepeatProducesNothing() {
        let shared = "thanks so much for tuning in tonight"
        XCTAssertEqual(shared.split(separator: " ").count, 7)

        let corpus = self.corpus(learning: ["\(shared) alpha bravo charlie delta",
                                            "\(shared) foxtrot golf hotel india"])
        XCTAssertEqual(corpus.repeatedBoilerplateSpans(in: words("\(shared) kilo lima mike november"),
                                                       episodeID: "this"),
                       [])
    }

    func testAnEightWordRepeatProducesExactlyThatSpan() {
        let shared = "thanks so much for tuning in again tonight"
        XCTAssertEqual(shared.split(separator: " ").count, PodcastBoilerplateCorpus.repeatedPhraseWordFloor)

        let corpus = self.corpus(learning: ["\(shared) alpha bravo charlie delta",
                                            "\(shared) foxtrot golf hotel india"])
        let episode = words("\(shared) kilo lima mike november")
        let spans = corpus.repeatedBoilerplateSpans(in: episode, episodeID: "this")

        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.source, .repeatedBoilerplate)
        XCTAssertEqual(spans.first?.start ?? -1, episode[0].start, accuracy: 0.001)
        XCTAssertEqual(spans.first?.end ?? -1, episode[7].end, accuracy: 0.001)
    }

    func testAPhraseInOnlyTwoEpisodesProducesNothing() {
        let shared = "thanks so much for tuning in again tonight friends"
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        corpus.learn(episodeID: "e0", words: words("\(shared) alpha bravo charlie"))

        XCTAssertEqual(corpus.repeatedBoilerplateSpans(in: words("\(shared) delta echo foxtrot"),
                                                       episodeID: "this"),
                       [])
    }

    func testTheNetworkPromoIsFoundAndLabelledAsOne() {
        let promo = """
            Get Sleepy is a production of Somber Studios. To listen at free, access our entire \
            catalog of episodes and support the show directly. Check out our premium feed by going \
            to get sleepy.com slash support. Now, a quick word from our sponsors.
            """
        let corpus = self.corpus(learning: ["\(promo) Ultra running shoes are all about space,",
                                            "\(promo) This episode is brought to you by Facebook."])

        let episode = words("\(promo) Tonight's story begins in a quiet garden.")
        let spans = corpus.repeatedBoilerplateSpans(in: episode, episodeID: "this")

        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.kind, .networkPromo)
        XCTAssertEqual(spans.first?.start ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(spans.first?.end ?? -1, episode[promo.split(separator: " ").count - 1].end, accuracy: 0.001)
    }

    private let taglineReadings = [
        "ep1": "Welcome, to get sleeping, where we listen, we relax, and we get sleepy. Thanks so much for tuning in.",
        "ep2": "Welcome to Get Sleeping, where we listen. We relax, and we get sleepy. My name's Thomas, and I'm your host.",
        "ep3": "Welcome to Get Sleepy. When we listen. We relax, and we get sleeping. As always, my name's Thomas and I'm your host.",
        "hive": "Welcome to Get Sleeping, where we lessen. We relax, and we get sleepy. I'm your host, Thomas.",
    ]

    private func taglineCorpus(excluding target: String) -> PodcastBoilerplateCorpus {
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        for (id, text) in taglineReadings.sorted(by: { $0.key < $1.key }) where id != target {
            corpus.learn(episodeID: id, words: words(text))
        }
        return corpus
    }

    func testTheTaglineSurvivesTheRecognisersVariance() {
        let episode = words(taglineReadings["ep1"]!)
        let span = taglineCorpus(excluding: "ep1").taglineSpan(in: episode, episodeID: "ep1")

        XCTAssertEqual(span?.source, .taglineBoundary)
        XCTAssertEqual(span?.kind, .showOpening)
        XCTAssertEqual(span?.start ?? -1, episode[0].start, accuracy: 0.001)
        XCTAssertEqual(span?.end ?? -1, episode[12].end, accuracy: 0.001)
    }

    func testTheHostsOwnIntroductionIsNotSweptIntoTheTagline() {
        let episode = words(taglineReadings["ep2"]!)
        let span = taglineCorpus(excluding: "ep2").taglineSpan(in: episode, episodeID: "ep2")

        XCTAssertNotNil(span)
        XCTAssertEqual(span?.end ?? -1, episode[12].end, accuracy: 0.001)
        let cutText = episode.prefix { $0.end <= (span?.end ?? 0) }.map(\.text).joined(separator: " ")
        XCTAssertFalse(cutText.contains("Thomas"))
    }

    func testATaglineNoOtherEpisodeConfirmsProducesNothing() {
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        corpus.learn(episodeID: "e0", words: words("Some other show says something else entirely tonight, friends."))
        corpus.learn(episodeID: "e1", words: words("And a third show says a third completely different thing."))

        XCTAssertNil(corpus.taglineSpan(in: words(taglineReadings["ep1"]!), episodeID: "this"))
    }

    func testASilentGapExtendsTheOpeningToTheEndOfTheBed() {
        var episode = words("we relax and we get sleepy", from: 80)
        episode.append(SpokenWord(text: "A", start: 106, end: 106.3))

        let span = PodcastBoilerplateCorpus.silenceExtensionSpan(in: episode, openingEnd: episode[5].end)
        XCTAssertEqual(span?.source, .silenceExtension)
        XCTAssertEqual(span?.kind, .showOpening)
        XCTAssertEqual(span?.start ?? -1, episode[5].end, accuracy: 0.001)
        XCTAssertEqual(span?.end ?? -1, 106, accuracy: 0.001)
    }

    func testNoGapProducesNoExtension() {
        var episode = words("we relax and we get sleepy", from: 80)
        episode.append(contentsOf: words("and this is where our story begins tonight", from: 82.4))

        XCTAssertNil(PodcastBoilerplateCorpus.silenceExtensionSpan(in: episode, openingEnd: episode[5].end))
    }

    func testAGapUnderTheFloorProducesNoExtension() {
        var episode = words("we relax and we get sleepy", from: 80)
        episode.append(SpokenWord(text: "Welcome", start: 82.4 + PodcastBoilerplateCorpus.silentGapFloor - 1,
                                  end: 83 + PodcastBoilerplateCorpus.silentGapFloor))

        XCTAssertNil(PodcastBoilerplateCorpus.silenceExtensionSpan(in: episode, openingEnd: episode[5].end))
    }

    func testAGapPastTheHorizonProducesNoExtension() {
        var episode = words("we relax and we get sleepy", from: 80)
        episode.append(SpokenWord(text: "Just", start: 340, end: 340.4))

        XCTAssertNil(PodcastBoilerplateCorpus.silenceExtensionSpan(in: episode, openingEnd: episode[5].end))
    }

    func testOpeningSpansChainPromoThenTaglineThenBed() {
        let promo = """
            Get Sleepy is a production of Somber Studios. To listen at free, access our entire \
            catalog of episodes and support the show directly. Now, a quick word from our sponsors.
            """
        let adSlots = ["ep2": "This episode is brought to you by a running shoe.",
                       "ep3": "The award winning airline programme rewards more than travel.",
                       "hive": "Whatever it takes on game day, it matters where you stay."]

        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        for (id, tagline) in taglineReadings.sorted(by: { $0.key < $1.key }) where id != "ep1" {
            corpus.learn(episodeID: id, words: words("\(promo) \(adSlots[id]!) \(tagline)"))
        }

        var episode = words("\(promo) A different advert entirely fills this slot today. \(taglineReadings["ep1"]!)")
        episode.append(SpokenWord(text: "Tonight", start: episode.last!.end + 20, end: episode.last!.end + 20.4))

        let spans = corpus.openingSpans(in: episode, episodeID: "ep1")
        XCTAssertEqual(spans.map(\.source), [.repeatedBoilerplate, .taglineBoundary, .silenceExtension])
        guard spans.count == 3 else { return }
        XCTAssertEqual(spans[0].kind, .networkPromo)
        XCTAssertEqual(spans[1].end, spans[2].start, accuracy: 0.001)
        XCTAssertEqual(spans[2].end, episode.last!.start, accuracy: 0.001)
        XCTAssertLessThan(spans[0].end, spans[1].start)
    }

    func testCorpusRoundTripsAndAnUnreadableOneMeansNoBoilerplateKnown() {
        var library = PodcastBoilerplateLibrary()
        library.learn(podcastID: show, episodeID: "e0", words: words("one two three four five six seven eight"))
        let encoded = try! JSONEncoder().encode(library)

        XCTAssertEqual(try! JSONDecoder().decode(PodcastBoilerplateLibrary.self, from: encoded)[show]
            .learnedEpisodeCount, 1)

        let damaged = Data(#"{"corpora":{"\#(show.uuidString)":{"openings":"not an array"}}}"#.utf8)
        let salvaged = try? JSONDecoder().decode(PodcastBoilerplateLibrary.self, from: damaged)
        XCTAssertEqual(salvaged?.corpora.count, 0)
        XCTAssertEqual(salvaged?[show].learnedEpisodeCount ?? -1, 0)
    }

    func testCorpusKeepsOnlyTheMostRecentEpisodes() {
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        for i in 0..<(PodcastBoilerplateCorpus.retainedEpisodeCount + 4) {
            corpus.learn(episodeID: "e\(i)", words: words("one two three four five six seven eight nine"))
        }
        XCTAssertEqual(corpus.learnedEpisodeCount, PodcastBoilerplateCorpus.retainedEpisodeCount)
        XCTAssertEqual(corpus.openings.first?.episodeID, "e4")
    }

    func testRelearningAnEpisodeReplacesItRatherThanCorroborating() {
        let shared = "thanks so much for tuning in again tonight friends"
        var corpus = PodcastBoilerplateCorpus(podcastID: show)
        corpus.learn(episodeID: "e0", words: words("\(shared) alpha bravo"))
        corpus.learn(episodeID: "e0", words: words("\(shared) alpha bravo"))

        XCTAssertEqual(corpus.learnedEpisodeCount, 1)
        XCTAssertEqual(corpus.repeatedBoilerplateSpans(in: words("\(shared) charlie delta"), episodeID: "this"),
                       [])
    }
}
