import XCTest
import os

final class ProblemReportTests: XCTestCase {

    func testAHangSaysWhetherTheAppWasOnScreenWhenItEnded() {
        XCTAssertEqual(ProblemReport.hangNumbers(seconds: 432.34, onScreen: false),
                       ["seconds": .number(432.3), "foreground": .flag(false)])
        XCTAssertEqual(ProblemReport.hangNumbers(seconds: 5.94, onScreen: true),
                       ["seconds": .number(5.9), "foreground": .flag(true)])
    }

    func testScrubbingTakesOutWhatIsTheirsAndKeepsTheReadings() {
        let line = #"11-08 09:14:02.118  PLAY "Dinner with Sam"  local playing@1.00x"#
        XCTAssertEqual(ReportScrubber.scrub(line), "11-08 09:14:02.118  PLAY ‹›  local playing@1.00x")

        XCTAssertEqual(ReportScrubber.scrub("🔎 food search  “oat milk latte”: 3 foods"), "🔎 food search  ‹›: 3 foods")
        XCTAssertEqual(ReportScrubber.scrub("signed out: noor@plan.example"), "signed out: ‹›")
        XCTAssertEqual(ReportScrubber.scrub("GET https://gmail.googleapis.com/gmail/v1/users/me/messages/abc?q=from:x failed"),
                       "GET https://gmail.googleapis.com/‹› failed")
        XCTAssertEqual(ReportScrubber.scrub("push token 0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c"), "push token ‹›")
        XCTAssertEqual(ReportScrubber.scrub("call +1 (415) 555-0134 now"), "call ‹› now")
        XCTAssertEqual(ReportScrubber.scrub("account 4111111111111111 charged"), "account ‹› charged")

        let power = "11-08 09:15:00.002  ⚡ POWER 60s  cpu=12.5% avg/40.1% max mem=512MB wakeups=1234 syscalls=12345678 csw=9876543"
        XCTAssertEqual(ReportScrubber.scrub(power), power)
        let storm = "11-08 09:15:00.002  🌀 STORM: occurrences↻ at 154/s  cpu=92% over 15s — occurrences↻×2310 TodayView×2290"
        XCTAssertEqual(ReportScrubber.scrub(storm), storm)
        XCTAssertEqual(ReportScrubber.scrub("day 2026-11-08 read"), "day 2026-11-08 read")
        XCTAssertEqual(ReportScrubber.scrub("id 3F2504E0-4F89-11D3-9A0C-0305E82C3301"), "id 3F2504E0-4F89-11D3-9A0C-0305E82C3301")
    }

    func testMarkedValuesGoWhateverTheyLookLike() {
        let title = ReportScrubber.mark("Pick up Lina")
        let line = "↻ missed  \(title): moved on to Nov 9, 3 missed"
        XCTAssertTrue(line.contains("Pick up Lina"))
        XCTAssertEqual(ReportScrubber.scrub(line), "↻ missed  ‹›: moved on to Nov 9, 3 missed")
        XCTAssertEqual(ReportScrubber.scrub("a " + ReportScrubber.mark("x\u{2069}y") + " b"), "a ‹› b")
        XCTAssertEqual(ReportScrubber.scrub("a \u{2068}secret"), "a ‹›")
        XCTAssertEqual(ReportScrubber.scrub(lines: (1...300).map { "line \($0)" }).count, 200)
        XCTAssertEqual(ReportScrubber.scrub(lines: (1...300).map { "line \($0)" }).last, "line 300")
    }

    func testPrivateValueOccupiesOneJournalLine() {
        let value = ReportScrubber.mark("first\r\nsecond\u{2028}third")
        XCTAssertEqual(value.components(separatedBy: .newlines).count, 1)
        XCTAssertEqual(ReportScrubber.scrub("event " + value + " ended"), "event ‹› ended")
    }

    func testReportContainsTheSelectedPromptAndAnswer() {
        struct Message: ReportConversationMessage { var id, role, text: String }
        let messages = [
            Message(id: "u1", role: "user", text: "First question"),
            Message(id: "t1", role: "tool", text: "private fixture"),
            Message(id: "a1", role: "assistant", text: "First answer"),
            Message(id: "u2", role: "user", text: "Later question"),
            Message(id: "a2", role: "assistant", text: "Later answer")
        ]
        XCTAssertEqual(ReportedAssistantTurn.select(messages, answerID: "a1")?.prompt, "First question")
        XCTAssertEqual(ReportedAssistantTurn.select(messages, answerID: "a1")?.answer, "First answer")
        XCTAssertEqual(ReportedAssistantTurn.select(messages, answerID: nil)?.id, "a2")
        XCTAssertNil(ReportedAssistantTurn.select(messages, answerID: "missing"))
        XCTAssertNil(ReportedAssistantTurn.select(messages, answerID: "t1"))
    }


    func testAConversationReportSaysWhatIsShownAndWhatIsStillWaiting() {
        let ids = (1...60).map { "m\($0)" }
        let waiting = [
            ReportedConversation.waiting("message", status: "failed", error: "WhatsApp is offline"),
            ReportedConversation.waiting("reaction", status: "sending", error: nil),
            ReportedConversation.waiting("reaction", status: "sent", error: ""),
        ]
        let reported = ReportedConversation(service: "whatsapp", kind: "group", transport: "mac", online: false,
                                            messageIDs: ids, waiting: waiting)
        let context = reported.context

        XCTAssertEqual(context["conversation"], .text("whatsapp"))
        XCTAssertEqual(context["chatKind"], .text("group"))
        XCTAssertEqual(context["transport"], .text("mac"))
        XCTAssertEqual(context["online"], .flag(false))
        XCTAssertEqual(context["messagesShown"], .number(60))
        XCTAssertEqual(context["messageIds"], .list(Array(ids.suffix(ReportedConversation.mostMessageIDs))))
        XCTAssertEqual(context["waiting"], .list(["message failed: WhatsApp is offline", "reaction sending", "reaction sent"]))
    }


    func testAKindGoesThreeTimesADay() {
        var allowance = ProblemReportAllowance()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let morning = Date(timeIntervalSince1970: 1_793_000_000)
        XCTAssertEqual((0..<5).map { _ in allowance.take("storm", now: morning, calendar: calendar) }, [true, true, true, false, false])
        XCTAssertTrue(allowance.take("hang", now: morning, calendar: calendar), "each kind has its own")
        let tomorrow = morning.addingTimeInterval(86_400)
        XCTAssertTrue(allowance.take("storm", now: tomorrow, calendar: calendar), "a new day starts again")
    }

    private let device = ProblemReport.Device(platform: "iphone", channel: "testflight", variant: "beta",
                                              version: "1.0 (84)", os: "27.1", model: "iPhone18,1")

    func testTheBodyIsWhatTheServiceTakes() throws {
        var report = ProblemReport(kind: .problem, page: "mail", note: "  The table is squashed \n")
        report.context = ["messageId": .text("18c2f0a1"), "messageIds": .list(["18c2f0a1", "18c2f0a0"]), "included": .flag(true)]
        report.numbers = ["seconds": .number(2.5)]
        report.attachments = [ProblemReport.Attachment(name: .mailHTML, type: "text/html", data: Data("<p>Hi</p>".utf8))]
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(report.body(device: device))) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "problem")
        XCTAssertEqual(json["page"] as? String, "mail")
        XCTAssertEqual(json["note"] as? String, "The table is squashed")
        XCTAssertEqual(json["variant"] as? String, "beta")
        XCTAssertEqual(json["device"] as? String, "iPhone18,1")
        XCTAssertNil(json["detector"])
        XCTAssertEqual((json["numbers"] as? [String: Any])?["seconds"] as? Double, 2.5)
        XCTAssertEqual((json["context"] as? [String: Any])?["messageIds"] as? [String], ["18c2f0a1", "18c2f0a0"])
        XCTAssertEqual((json["context"] as? [String: Any])?["included"] as? Bool, true)
        let attachment = try XCTUnwrap((json["attachments"] as? [[String: String]])?.first)
        XCTAssertEqual(attachment["name"], "mail-html")
        XCTAssertEqual(attachment["data"].flatMap { Data(base64Encoded: $0) }, Data("<p>Hi</p>".utf8))

        var spike = ProblemReport(kind: .spike, detector: .metricKitCrash, signature: String(repeating: "x", count: 400), page: "nowhere")
        spike.note = "   "
        let spikeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(spike.body(device: device))) as? [String: Any])
        XCTAssertEqual(spikeJSON["detector"] as? String, "metrickit-crash")
        XCTAssertEqual((spikeJSON["signature"] as? String)?.count, 300)
        XCTAssertEqual(spikeJSON["page"] as? String, "other", "a page off the list")
        XCTAssertNil(spikeJSON["note"], "an empty note isn't sent")
        XCTAssertNil(spikeJSON["attachments"])
    }

    func testALongTextKeepsItsEnd() throws {
        let text = String(repeating: "a", count: 300 * 1024) + "the end"
        let attachment = try XCTUnwrap(ProblemReport.Attachment.text(.log, text))
        XCTAssertEqual(attachment.data.count, ProblemReport.Attachment.Name.log.most)
        XCTAssertTrue(String(decoding: attachment.data, as: UTF8.self).hasSuffix("the end"))
        XCTAssertNil(ProblemReport.Attachment.text(.log, ""))
    }

    func testTheRequestIsAnonymous() throws {
        let request = ProblemReportOutbox.request(body: Data("{}".utf8), host: "service.test")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://service.test/v1/reports")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testValuesRoundTrip() throws {
        let values: [String: ProblemReport.Value] = ["a": .number(1.5), "b": .flag(false), "c": .text("x"), "d": .list(["y"])]
        XCTAssertEqual(try JSONDecoder().decode([String: ProblemReport.Value].self, from: JSONEncoder().encode(values)), values)
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "problem-reports-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private final class FakeService: @unchecked Sendable {
        private let lock = NSLock()
        var answers: [Int?] = []
        private(set) var ids: [String] = []
        private(set) var bodies: [[String: Any]] = []
        func take(_ request: URLRequest) -> Int? {
            lock.lock(); defer { lock.unlock() }
            if let body = request.httpBody, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                ids.append(json["id"] as? String ?? "?")
                bodies.append(json)
            }
            return answers.isEmpty ? 204 : answers.removeFirst()
        }
    }

    private func attachmentNames(_ body: [String: Any]?) -> [String] {
        (body?["attachments"] as? [[String: String]])?.compactMap { $0["name"] } ?? []
    }

    private var personsReport: ProblemReport {
        var report = ProblemReport(id: "mine-00001", kind: .problem, page: "plan", note: "The day starts an hour late")
        report.context = ["start": .text("2026-12-18T00:00:00Z"), "ids": .list(["e1", "e2"]), "included": .flag(true)]
        return report
    }

    private let shot = ProblemReport.Attachment(name: .screenshot, type: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF]))
    private let log = ProblemReport.Attachment(name: .log, type: "text/plain", data: Data("08:22:47  📝 report opened".utf8))

    private final class Journal: @unchecked Sendable {
        private let lock = NSLock()
        private var written: [String] = []
        func write(_ event: String, _ detail: String) { lock.lock(); written.append("\(event) \(detail)"); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return written }
    }

    private func ready(_ parts: ProblemReportPreparation) async {
        _ = await parts.screenshot?.value(before: .now + .seconds(5))
        _ = await parts.log?.value(before: .now + .seconds(5))
        _ = await parts.page?.value(before: .now + .seconds(5))
    }

    func testSendSavesTheReportAndCallsTheServiceBeforeSlowPartsFinish() async throws {
        let place = folder()
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: place, journal: { journal.write($0, $1) })
        let (screenshotDone, finishScreenshot) = AsyncStream<Void>.makeStream()
        let encoded = OSAllocatedUnfairLock(initialState: false)
        let shot = shot
        let log = log
        let parts = ProblemReportPreparation.start(
            screenshot: { for await _ in screenshotDone {}; encoded.withLock { $0 = true }; return shot },
            log: { log }, page: nil)
        _ = await parts.log?.value(before: .now + .seconds(5))
        let service = FakeService()
        let encodedWhenSent = OSAllocatedUnfairLock<Bool?>(initialState: nil)

        let submitted = outbox.submit(personsReport, device: device, preparing: parts, waitingAtMost: .milliseconds(50),
                                      host: "service.test", transport: { request in
            encodedWhenSent.withLock { $0 = encoded.withLock { $0 } }
            return service.take(request)
        })
        let delivery = try XCTUnwrap(submitted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: place.appending(path: "report-mine-00001.json").path),
                      "on disk the moment Send is pressed")

        let result = await delivery.value
        XCTAssertEqual(result, .sent(id: "mine-00001", omitted: ["screenshot"]))
        XCTAssertEqual(encodedWhenSent.withLock { $0 }, false, "sent without waiting for the slow part")
        XCTAssertEqual(service.ids, ["mine-00001"])
        XCTAssertEqual(attachmentNames(service.bodies.first), ["log"])
        XCTAssertEqual((service.bodies.first?["context"] as? [String: Any])?["withoutAttachments"] as? [String], ["screenshot"])
        XCTAssertNil((service.bodies.first?["context"] as? [String: Any])?["partial"])
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(journal.lines.filter { $0.hasPrefix("📝 report saved id=mine-000 ") }.count, 2, journal.lines.joined(separator: "\n"))
        XCTAssertTrue(journal.lines.contains { $0.hasPrefix("📝 report sending id=mine-000 ") })
        XCTAssertTrue(journal.lines.contains("📝 report sent id=mine-000 status=204"))
        finishScreenshot.finish()
    }

    func testAReportBeingFinishedIsNotSentHalfMade() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let (screenshotDone, finishScreenshot) = AsyncStream<Void>.makeStream()
        let shot = shot
        let log = log
        let parts = ProblemReportPreparation.start(screenshot: { for await _ in screenshotDone {}; return shot }, log: { log }, page: nil)
        _ = await parts.log?.value(before: .now + .seconds(5))
        let service = FakeService()
        let delivery = try XCTUnwrap(outbox.submit(personsReport, device: device, preparing: parts, waitingAtMost: .seconds(5),
                                                   host: "service.test", transport: { service.take($0) }))
        let meanwhile = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: true, promptly: true)
        XCTAssertNil(meanwhile, "an upload already going leaves it alone")
        finishScreenshot.finish()
        let result = await delivery.value
        XCTAssertEqual(result, .sent(id: "mine-00001", omitted: []))
        XCTAssertEqual(service.ids, ["mine-00001"])
        XCTAssertEqual(attachmentNames(service.bodies.first), ["screenshot", "log"])
    }

    func testPreparedPartsGoOutWithTheReport() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let shot = shot
        let log = log
        let page = ProblemReport.Attachment(name: .mailPlain, type: "text/plain", data: Data("Hi".utf8))
        let parts = ProblemReportPreparation.start(screenshot: { shot }, log: { log }, page: { [page] })
        await ready(parts)
        let service = FakeService()
        let delivery = try XCTUnwrap(outbox.submit(personsReport, device: device, preparing: parts,
                                                   host: "service.test", transport: { service.take($0) }))
        let result = await delivery.value
        XCTAssertEqual(result, .sent(id: "mine-00001", omitted: []))
        XCTAssertEqual(attachmentNames(service.bodies.first), ["screenshot", "mail-plain", "log"])

        let leftOut = try XCTUnwrap(outbox.submit(ProblemReport(id: "mine-00002", kind: .problem, page: "plan"), device: device,
                                                  preparing: parts.choosing(screenshot: false, page: false),
                                                  host: "service.test", transport: { service.take($0) }))
        _ = await leftOut.value
        XCTAssertEqual(attachmentNames(service.bodies.last), ["log"], "what the person turned off stays out")
    }

    func testAFailedFirstSendIsRetriedOnTheNextTrigger() async throws {
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: folder(), journal: { journal.write($0, $1) })
        let service = FakeService()
        let transport: ProblemReportOutbox.Transport = { service.take($0) }
        let now = Date()

        service.answers = [nil]
        let offline = await outbox.deliver(personsReport, device: device, host: "service.test", transport: transport, now: now)
        XCTAssertEqual(offline, .queued(id: "mine-00001", omitted: []))
        XCTAssertTrue(journal.lines.contains("📝 report failed id=mine-000 status=none retry=60s"), journal.lines.joined(separator: "\n"))
        let tick = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(5), automatic: true)
        XCTAssertNil(tick, "a timer tick waits out the backoff")
        let foreground = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(5),
                                           automatic: true, promptly: true)?.value
        XCTAssertEqual(foreground, 1, "coming forward or back online sends at once")

        service.answers = [503, 503, 503]
        await outbox.add(ProblemReport(id: "mine-00002", kind: .problem, page: "mail"), device: device)
        for attempt in 1...3 {
            _ = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(Double(attempt) * 61),
                                  automatic: true)?.value
        }
        let later = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(4 * 61), automatic: true)?.value
        XCTAssertEqual(later, 1, "a person's report waits at most a minute between tries")
        XCTAssertEqual(service.ids, ["mine-00001", "mine-00001", "mine-00002", "mine-00002", "mine-00002", "mine-00002"])
    }

    @MainActor
    func testComingForwardReconnectingAndATimerTriggerRetries() async throws {
        var flushes: [Bool] = []
        let waiting = OSAllocatedUnfairLock(initialState: true)
        let retry = ProblemReportRetry(every: .milliseconds(10), isActive: { true }, waiting: { waiting.withLock { $0 } },
                                       flush: { flushes.append($0) })
        retry.network(satisfied: true)
        XCTAssertEqual(flushes, [], "the first reading is not a change")
        retry.network(satisfied: false)
        retry.network(satisfied: true)
        XCTAssertEqual(flushes, [true], "back online")
        let deadline = Date().addingTimeInterval(5)
        while flushes.count < 3, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Array(flushes.dropFirst()).prefix(2), [false, false], "the timer keeps trying")
        waiting.withLock { $0 = false }
        while retry.isTicking, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(retry.isTicking, "it stops when nothing waits")
        retry.cameForward()
        XCTAssertEqual(flushes.last, true, "coming forward")

        let inactive = ProblemReportRetry(every: .milliseconds(10), isActive: { false }, waiting: { true }, flush: { _ in })
        inactive.keepTrying()
        XCTAssertFalse(inactive.isTicking, "no timer while the app is in the background")
    }

    func testATooLargeOrRefusedReportGoesAgainWithoutAttachments() async throws {
        for status in [413, 400] {
            let journal = Journal()
            let outbox = ProblemReportOutbox(folder: folder(), journal: { journal.write($0, $1) })
            let service = FakeService()
            service.answers = [status, 204]
            var report = personsReport
            report.attachments = [shot, log]
            let result = await outbox.deliver(report, device: device, host: "service.test", transport: { service.take($0) })
            XCTAssertEqual(result, .sent(id: "mine-00001", omitted: ["screenshot", "log"]), "\(status)")
            XCTAssertEqual(service.bodies.count, 2)
            XCTAssertEqual(attachmentNames(service.bodies.first), ["screenshot", "log"])
            let second = try XCTUnwrap(service.bodies.last)
            XCTAssertEqual(attachmentNames(second), [])
            XCTAssertEqual(second["note"] as? String, "The day starts an hour late")
            XCTAssertEqual(second["page"] as? String, "plan")
            let context = try XCTUnwrap(second["context"] as? [String: Any])
            XCTAssertEqual(context["withoutAttachments"] as? [String], ["screenshot", "log"])
            XCTAssertEqual(context["ids"] as? [String], ["e1", "e2"])
            XCTAssertTrue(journal.lines.contains("📝 report failed id=mine-000 status=\(status) retry=now without=screenshot,log"))
        }
    }

    func testAReportSavedAtSendIsSentAtTheNextStart() async throws {
        let place = folder()
        let quit = ProblemReportOutbox(folder: place)
        let log = log
        let parts = ProblemReportPreparation.start(screenshot: { try? await Task.sleep(for: .seconds(600)); return nil },
                                                   log: { log }, page: nil)
        _ = await parts.log?.value(before: .now + .seconds(5))
        let (answer, release) = AsyncStream<Void>.makeStream()
        let delivery = try XCTUnwrap(quit.submit(personsReport, device: device, preparing: parts, waitingAtMost: .seconds(600),
                                                 host: "service.test", transport: { _ in for await _ in answer {}; return nil }))

        let next = ProblemReportOutbox(folder: place)
        let service = FakeService()
        let sent = await next.send(host: "service.test", transport: { service.take($0) }, automatic: false)?.value
        XCTAssertEqual(sent, 1)
        let body = try XCTUnwrap(service.bodies.first)
        XCTAssertEqual(body["id"] as? String, "mine-00001")
        XCTAssertEqual(body["note"] as? String, "The day starts an hour late")
        XCTAssertEqual(body["device"] as? String, "iPhone18,1")
        let context = try XCTUnwrap(body["context"] as? [String: Any])
        XCTAssertEqual(context["included"] as? Bool, true)
        XCTAssertEqual(context["partial"] as? Bool, true)
        XCTAssertEqual(attachmentNames(body), ["log"], "what was prepared by Send")

        parts.cancel()
        release.finish()
        _ = await delivery.value
    }

    func testNothingIsLostWhenTheProcessEndsBetweenSendAndTheResponse() async throws {
        let place = folder()
        let quit = ProblemReportOutbox(folder: place)
        let shot = shot
        let log = log
        let parts = ProblemReportPreparation.start(screenshot: { shot }, log: { log }, page: nil)
        await ready(parts)
        let (asked, noteAsked) = AsyncStream<Void>.makeStream()
        let (answer, release) = AsyncStream<Void>.makeStream()
        let delivery = try XCTUnwrap(quit.submit(personsReport, device: device, preparing: parts, host: "service.test",
                                                 transport: { _ in noteAsked.yield(); for await _ in answer {}; return nil }))
        for await _ in asked { break }

        let next = ProblemReportOutbox(folder: place)
        let service = FakeService()
        let sent = await next.send(host: "service.test", transport: { service.take($0) }, automatic: false)?.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(attachmentNames(service.bodies.first), ["screenshot", "log"])
        XCTAssertNil((service.bodies.first?["context"] as? [String: Any])?["partial"])

        release.finish()
        let unanswered = await delivery.value
        XCTAssertEqual(unanswered, .queued(id: "mine-00001", omitted: []))
    }

    func testAnUnreadableReportIsKeptAndSaysWhy() async throws {
        let place = folder()
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: place, journal: { journal.write($0, $1) })
        let garbled = place.appending(path: "report-garbled-0001.json")
        try Data("{ not a report".utf8).write(to: garbled)
        await outbox.add(personsReport, device: device)
        await outbox.add(ProblemReport(id: "spike-0001", kind: .spike, detector: .cpu, page: "plan"), device: device)
        let service = FakeService()
        for _ in 0..<2 { _ = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: true)?.value }
        await outbox.discard(automaticOnly: true)

        XCTAssertEqual(service.ids, ["mine-00001", "spike-0001"], "the rest still goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: garbled.path(percentEncoded: false)), "kept for a later version or a person to read")
        XCTAssertEqual(journal.lines.filter { $0 == "📝 report failed file=report-garbled-0001.json status=none retry=none reason=unreadable" }.count, 1,
                       journal.lines.joined(separator: "\n"))
        let empty = await outbox.isEmpty()
        XCTAssertTrue(empty, "nothing the outbox can send keeps the timer going")
    }

    func testAnAttachmentTheServiceWouldRefuseIsLeftOutAndTheRestGoes() async throws {
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: folder(), journal: { journal.write($0, $1) })
        var report = personsReport
        report.attachments = [
            ProblemReport.Attachment(name: .screenshot, type: "image/jpeg", data: Data(count: ProblemReport.Attachment.Name.screenshot.most + 1)),
            ProblemReport.Attachment(name: .log, type: "application/octet-stream", data: Data("x".utf8)),
            ProblemReport.Attachment(name: .mailPlain, type: "text/plain", data: Data("Hi".utf8)),
            ProblemReport.Attachment(name: .mailPlain, type: "text/plain", data: Data("Again".utf8)),
        ]
        let service = FakeService()
        let result = await outbox.deliver(report, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(result, .sent(id: "mine-00001", omitted: ["screenshot", "log", "mail-plain"]))
        let body = try XCTUnwrap(service.bodies.first)
        XCTAssertEqual(attachmentNames(body), ["mail-plain"])
        XCTAssertEqual((body["context"] as? [String: Any])?["withoutAttachments"] as? [String], ["screenshot", "log", "mail-plain"])
        XCTAssertTrue(journal.lines.contains { $0.hasPrefix("📝 report sending id=mine-000 ") && $0.hasSuffix(" without=screenshot,log,mail-plain") },
                      journal.lines.joined(separator: "\n"))
    }

    func testAPersonsReportTheServiceRefusesIsKeptAndTriedAgainNextLaunch() async throws {
        let place = folder()
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: place, journal: { journal.write($0, $1) })
        let service = FakeService()
        service.answers = [400, 400]
        let result = await outbox.deliver(personsReport, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(result, .refused(id: "mine-00001"))
        XCTAssertTrue(journal.lines.contains("📝 report failed id=mine-000 status=400 retry=now without=context"))
        XCTAssertTrue(journal.lines.contains("📝 report failed id=mine-000 status=400 retry=next launch reason=refused"))
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, ["mine-00001"], "kept")
        let again = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: true, promptly: true)
        XCTAssertNil(again, "not hammered this launch")

        let nextLaunch = ProblemReportOutbox(folder: place)
        let sent = await nextLaunch.send(host: "service.test", transport: { service.take($0) }, automatic: true)?.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(service.ids, ["mine-00001", "mine-00001", "mine-00001"])
        XCTAssertEqual((service.bodies.last?["context"] as? [String: Any])?["ids"] as? [String], ["e1", "e2"], "kept whole for the next try")
    }

    func testARefusedReportKeepsItsScreenshotAndLogForTheNextLaunch() async throws {
        let place = folder()
        let outbox = ProblemReportOutbox(folder: place)
        let service = FakeService()
        service.answers = [400, 400, 400]
        var report = personsReport
        report.attachments = [shot, log]
        let result = await outbox.deliver(report, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(result, .refused(id: "mine-00001"))
        XCTAssertEqual(service.bodies.count, 3)

        let nextLaunch = ProblemReportOutbox(folder: place)
        let sent = await nextLaunch.send(host: "service.test", transport: { service.take($0) }, automatic: true)?.value
        XCTAssertEqual(sent, 1)
        let delivered = try XCTUnwrap(service.bodies.last)
        XCTAssertEqual(attachmentNames(delivered), ["screenshot", "log"])
        XCTAssertEqual(delivered["note"] as? String, "The day starts an hour late")
        XCTAssertNil((delivered["context"] as? [String: Any])?["withoutAttachments"])
    }

    func testAReportStillRefusedWithoutAttachmentsGoesWithItsWordsAlone() async throws {
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: folder(), journal: { journal.write($0, $1) })
        let service = FakeService()
        service.answers = [400, 400, 204]
        var report = personsReport
        report.numbers = ["seconds": .number(2)]
        report.attachments = [shot, log]
        let result = await outbox.deliver(report, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(result, .sent(id: "mine-00001", omitted: ["screenshot", "log", "context"]))
        let words = try XCTUnwrap(service.bodies.last)
        XCTAssertEqual(words["note"] as? String, "The day starts an hour late")
        XCTAssertEqual(words["page"] as? String, "plan")
        XCTAssertEqual(attachmentNames(words), [])
        XCTAssertEqual((words["numbers"] as? [String: Any])?.isEmpty, true)
        let context = try XCTUnwrap(words["context"] as? [String: Any])
        XCTAssertEqual(context["leftOut"] as? [String], ["*"])
        XCTAssertEqual(context["withoutAttachments"] as? [String], ["screenshot", "log"])
        XCTAssertEqual(context.count, 2)
        XCTAssertTrue(journal.lines.contains("📝 report failed id=mine-000 status=400 retry=now without=context"))
    }

    func testEveryBodyFitsTheServiceRulesAndNamesWhatItLeftOut() throws {
        func context(_ facts: [String: ProblemReport.Value]) throws -> [String: Any] {
            var report = personsReport
            report.context = facts
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(report.body(device: device))) as? [String: Any])
            return try XCTUnwrap(json["context"] as? [String: Any])
        }
        let longID = "ext:google-event:" + String(repeating: "A", count: 189)
        let week = try context(["start": .text("2026-12-28T05:00:00Z"), "ids": .list(["travel-1", longID, "ext:google-event:short"]), "included": .flag(true)])
        XCTAssertEqual(week["ids"] as? [String], ["travel-1", "ext:google-event:short"])
        XCTAssertEqual(week["leftOut"] as? [String], ["ids"])
        XCTAssertEqual(week["start"] as? String, "2026-12-28T05:00:00Z")
        XCTAssertEqual(week["included"] as? Bool, true)

        let odd = try context(["bad key!": .number(1), "text": .text(String(repeating: "x", count: 1999) + "😀"), "page": .text("week")])
        XCTAssertEqual(odd["text"] as? String, String(repeating: "x", count: 1999), "a cut never splits a character")
        XCTAssertEqual(odd["page"] as? String, "week")
        XCTAssertEqual(odd["leftOut"] as? [String], ["?", "text"])

        let many = try context(Dictionary(uniqueKeysWithValues: (0..<60).map { ("k\($0)", ProblemReport.Value.flag(true)) }))
        XCTAssertEqual(many.count, ProblemReport.mostFacts)
        XCTAssertEqual((many["leftOut"] as? [String])?.count, 60 - (ProblemReport.mostFacts - 1))

        let huge = try context(Dictionary(uniqueKeysWithValues: (0..<39).map { ("k\($0)", ProblemReport.Value.text(String(repeating: "y", count: 1990))) }))
        XCTAssertEqual(huge as? [String: [String]], ["leftOut": ["*"]])
    }

    func testABodyIsBuiltWhateverTheValuesAndNote() throws {
        var report = personsReport
        report.numbers = ["seconds": .number(.nan), "count": .number(3)]
        report.context["ratio"] = .number(.infinity)
        report.note = "Broken 👨‍💻\r\nsee\u{200B} here\t" + String(repeating: "😀", count: 2500)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(report.body(device: device))) as? [String: Any])
        let numbers = try XCTUnwrap(json["numbers"] as? [String: Any])
        XCTAssertEqual(numbers["count"] as? Double, 3)
        XCTAssertEqual(numbers["leftOut"] as? [String], ["seconds"])
        XCTAssertNil((json["context"] as? [String: Any])?["ratio"])
        XCTAssertEqual((json["context"] as? [String: Any])?["leftOut"] as? [String], ["ratio"])
        let note = try XCTUnwrap(json["note"] as? String)
        XCTAssertTrue(note.hasPrefix("Broken 👨💻\nsee here\t😀"), note.prefix(30).description)
        XCTAssertLessThanOrEqual(note.utf16.count, ProblemReport.mostNote)
        XCTAssertFalse(note.unicodeScalars.contains { $0.value == 0x200D || $0.value == 0x0D || $0.value == 0x200B })
    }

    func testReportsWaitUntilTheServiceHasThem() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        let transport: ProblemReportOutbox.Transport = { service.take($0) }
        let first = ProblemReport(id: "first-0001", kind: .problem, page: "plan")
        let second = ProblemReport(id: "second-0001", kind: .spike, detector: .storm, page: "plan")
        await outbox.add(first, device: device)
        await outbox.add(second, device: device)

        service.answers = [nil]
        let now = Date()
        let offline = await outbox.send(host: "service.test", transport: transport, now: now, automatic: true)?.value
        XCTAssertEqual(offline, 0)
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, ["first-0001", "second-0001"])
        let tooSoon = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(5), automatic: true)
        XCTAssertNil(tooSoon, "backs off after a failure")

        let sent = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(61), automatic: true)?.value
        XCTAssertEqual(sent, 2)
        XCTAssertEqual(service.ids, ["first-0001", "first-0001", "second-0001"])
        let empty = await outbox.waiting()
        XCTAssertEqual(empty, [])
    }

    func testARefusedSpikeIsDroppedAndSaysWhy() async throws {
        let journal = Journal()
        let outbox = ProblemReportOutbox(folder: folder(), journal: { journal.write($0, $1) })
        let service = FakeService()
        service.answers = [400, 413]
        await outbox.add(ProblemReport(id: "bad-00001", kind: .spike, detector: .cpu, page: "plan"), device: device)
        await outbox.add(ProblemReport(id: "big-00001", kind: .spike, detector: .hang, page: "plan",
                                       attachments: [ProblemReport.Attachment(name: .stack, type: "text/plain", data: Data("x".utf8))]), device: device)
        _ = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: true)?.value
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(service.ids, ["bad-00001", "big-00001"], "a spike is not sent again")
        XCTAssertTrue(journal.lines.contains("📝 report dropped id=bad-0000 reason=refused status=400"))
        XCTAssertTrue(journal.lines.contains("📝 report dropped id=big-0000 reason=refused status=413"))
    }

    func testWithShareUsageOffOnlyThePersonsOwnGo() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        await outbox.add(ProblemReport(id: "spike-0001", kind: .spike, detector: .cpu, page: "plan"), device: device)
        await outbox.add(ProblemReport(id: "mine-00001", kind: .problem, page: "mail"), device: device)
        _ = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: false)?.value
        XCTAssertEqual(service.ids, ["mine-00001"])
        await outbox.discard(automaticOnly: true)
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, [])
    }

    func testAFullOutboxLetsAutomaticReportsGoFirst() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        await outbox.add(ProblemReport(id: "mine-00000", kind: .problem, page: "mail"), device: device)
        for n in 1...ProblemReportOutbox.mostWaiting {
            await outbox.add(ProblemReport(id: "spike-\(String(format: "%04d", n))", kind: .spike, detector: .cpu, page: "plan"), device: device)
        }
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting.count, ProblemReportOutbox.mostWaiting)
        XCTAssertEqual(waiting.first, "mine-00000", "his own report stays")
        XCTAssertFalse(waiting.contains("spike-0001"), "the oldest spike made room")
    }

    func testTheAllowanceOutlivesTheProcess() async throws {
        let place = folder()
        let outbox = ProblemReportOutbox(folder: place)
        for _ in 0..<3 { _ = await outbox.allow("storm") }
        let again = ProblemReportOutbox(folder: place)
        let allowed = await again.allow("storm")
        XCTAssertFalse(allowed)
    }

    func testTheMainThreadsStackIsReadWhileItWaits() throws {
        MainThreadSampler.remember()
        let done = DispatchSemaphore(value: 0)
        var sample: String?
        DispatchQueue.global().async {
            usleep(100_000)
            sample = MainThreadSampler.sample()
            done.signal()
        }
        done.wait()
        let text = try XCTUnwrap(sample, "no stack")
        let frames = text.split(separator: "\n").prefix { !$0.isEmpty }
        XCTAssertGreaterThan(frames.count, 3, text)
        XCTAssertTrue(text.contains("Binary images:"), text)
        XCTAssertTrue(text.contains("libsystem_kernel") || text.contains("libdispatch"), "it was waiting: \(text)")
        XCTAssertNil(MainThreadSampler.sample().flatMap { _ in "read on the main thread" }, "it never reads its own thread")
    }

    func testTheBusiestThreadIsFoundByNameAndItsStackRead() throws {
        let stop = OSAllocatedUnfairLock(initialState: false)
        let started = DispatchSemaphore(value: 0)
        let burner = Thread {
            started.signal()
            var spins = 0
            while !stop.withLock({ $0 }) { spins &+= 1 }
            XCTAssertGreaterThan(spins, 0)
        }
        burner.name = "cpu-burner"
        burner.start()
        started.wait()
        let before = Dictionary(MainThreadSampler.threadTimes().map { ($0.id, $0.seconds) }, uniquingKeysWith: { first, _ in first })
        usleep(300_000)
        let top = MainThreadSampler.busiest(since: before, now: MainThreadSampler.threadTimes())
        let stack = top.flatMap { MainThreadSampler.sample(threadID: $0.thread.id) }
        stop.withLock { $0 = true }
        let busiest = try XCTUnwrap(top)
        XCTAssertEqual(busiest.thread.name, "cpu-burner")
        XCTAssertGreaterThan(busiest.used, 0.1)
        let text = try XCTUnwrap(stack, "no stack")
        XCTAssertGreaterThan(text.split(separator: "\n").prefix { !$0.isEmpty }.count, 1, text)
        XCTAssertTrue(text.contains("Binary images:"), text)
        XCTAssertNil(MainThreadSampler.sample(threadID: MainThreadSampler.currentThreadID()), "it never reads its own thread")
    }

    func testAutomatedTestAndAuditProcessesDoNotReportToLiveD1() throws {
        XCTAssertFalse(ProblemReportOutbox.isAutomatedTestProcess(arguments: ["Banana"], environment: [:]))
        XCTAssertTrue(ProblemReportOutbox.isAutomatedTestProcess(
            arguments: ["Banana"], environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]))
        XCTAssertTrue(ProblemReportOutbox.isAutomatedTestProcess(
            arguments: ["Banana"], environment: ["XCTestSessionIdentifier": "session-1"]))
        for flag in ["--ui-audit", "--ui-preview", "--no-problem-reports"] {
            XCTAssertTrue(ProblemReportOutbox.isAutomatedTestProcess(arguments: ["Banana", flag], environment: [:]), flag)
        }
        XCTAssertTrue(ProblemReportOutbox.isAutomatedTestProcess(), "live XCTest process must be detected")

        let reporterURL = SourceTree.root.appending(path: "Banana/Model/ProblemReports/ProblemReporter.swift")
        let source = try String(contentsOf: reporterURL, encoding: .utf8)
        XCTAssertTrue(source.contains("!ProblemReportOutbox.isAutomatedTestProcess()"))
    }

    func testManualProblemReportSendsAheadOfQueuedSpikesEvenWhenSpikesAreRateLimited() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        await outbox.add(ProblemReport(id: "a-spike-0001", kind: .spike, detector: .storm, page: "plan"), device: device)
        await outbox.add(ProblemReport(id: "a-spike-0002", kind: .spike, detector: .cpu, page: "mail"), device: device)
        await outbox.add(ProblemReport(id: "z-manual-0001", kind: .problem, page: "mail", note: "User note"), device: device)

        let transport: ProblemReportOutbox.Transport = { request in
            service.answers = []
            guard let body = request.httpBody,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let kind = json["kind"] as? String else { return 400 }
            let status = kind == "problem" ? 204 : 429
            service.answers = [status]
            return service.take(request)
        }

        let now = Date()
        let sent = await outbox.send(host: "service.test", transport: transport, now: now, automatic: true)?.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(service.ids, ["z-manual-0001", "a-spike-0001"])
        let remaining = await outbox.waiting()
        XCTAssertEqual(remaining, ["a-spike-0001", "a-spike-0002"])
        let backedOff = await outbox.send(host: "service.test", transport: transport, now: now.addingTimeInterval(5), automatic: true)
        XCTAssertNil(backedOff)
    }

    func testManualProblemReportAddedDuringRateLimitedSpikeStillDrains() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let device = self.device
        await outbox.add(ProblemReport(id: "a-spike-0001", kind: .spike, detector: .storm, page: "plan"), device: device)

        let lock = NSLock()
        var recorded: [String] = []
        var addedManual = false

        let transport: ProblemReportOutbox.Transport = { request in
            let body = request.httpBody ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            let id = json["id"] as? String ?? "?"
            let kind = json["kind"] as? String ?? "?"
            let shouldAdd: Bool = {
                lock.lock(); defer { lock.unlock() }
                recorded.append(id)
                if kind == "spike", !addedManual {
                    addedManual = true
                    return true
                }
                return false
            }()
            if shouldAdd {
                await outbox.add(ProblemReport(id: "z-manual-0002", kind: .problem, page: "plan", note: "Arrived in flight"), device: device)
                return 429
            }
            return 204
        }

        let sent = await outbox.send(host: "service.test", transport: transport, now: Date(), automatic: true)?.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(recorded, ["a-spike-0001", "z-manual-0002"])
        let remaining = await outbox.waiting()
        XCTAssertEqual(remaining, ["a-spike-0001"])
    }

    func testPreparationReportsTimedOutPartsSeparatelyFromNilResults() async {
        let (slowShot, finishShot) = AsyncStream<Void>.makeStream()
        let (slowPage, finishPage) = AsyncStream<Void>.makeStream()
        let parts = ProblemReportPreparation.start(
            screenshot: { for await _ in slowShot {}; return nil },
            log: { nil },
            page: { for await _ in slowPage {}; return [] })
        _ = await parts.log?.value(before: .now + .seconds(5))
        let prepared = await parts.attachments(before: .now + .milliseconds(40))
        XCTAssertEqual(prepared.attachments, [])
        XCTAssertEqual(prepared.timedOut, ["screenshot", "page"])
        finishShot.finish()
        finishPage.finish()
        parts.cancel()

        let (slowLog, finishLog) = AsyncStream<Void>.makeStream()
        let slowLogParts = ProblemReportPreparation.start(
            screenshot: nil,
            log: { for await _ in slowLog {}; return nil },
            page: nil)
        let logPrepared = await slowLogParts.attachments(before: .now + .milliseconds(40))
        XCTAssertEqual(logPrepared.timedOut, ["log"])
        finishLog.finish()
        slowLogParts.cancel()
    }

    func testDeliveryToastMessagesDistinguishFullDegradedQueuedAndRefusedOutcomes() {
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: []).toastMessage, "Report sent")
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: ["screenshot"]).toastMessage, "Report sent without screenshot")
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: ["screenshot", "log"]).toastMessage, "Report sent without screenshot or log")
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: ["page"]).toastMessage, "Report sent without page details")
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: ["context"]).toastMessage, "Report sent without context")
        XCTAssertEqual(ProblemReportOutbox.Delivery.sent(id: "1", omitted: ["screenshot", "log", "context"]).toastMessage,
                       "Report sent without attachments or context")
        XCTAssertEqual(ProblemReportOutbox.Delivery.queued(id: "1", omitted: []).toastMessage,
                       "Report saved, it will send when you're online")
        XCTAssertEqual(ProblemReportOutbox.Delivery.queued(id: "1", omitted: ["screenshot"]).toastMessage,
                       "Report saved without screenshot; it will send when you're online")
        XCTAssertEqual(ProblemReportOutbox.Delivery.refused(id: "1").toastMessage, "Server refused the report")
    }

    func testBackgroundDeliveryOwnsReportUntilTransportReturns() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let report = personsReport
        await outbox.add(report, device: device)
        let service = FakeService()
        service.answers = [204]
        let sent = await outbox.send(host: "service.test", transport: { request in
            let retry = await outbox.retry(id: report.id, host: "service.test", transport: { service.take($0) })
            let editable = await outbox.userReport(id: report.id)
            let discarded = await outbox.discard(id: report.id)
            XCTAssertNil(retry)
            XCTAssertNil(editable)
            XCTAssertFalse(discarded)
            return service.take(request)
        }, automatic: false)?.value
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(service.bodies.count, 1)
        let pending = await outbox.pendingUserReports()
        XCTAssertTrue(pending.isEmpty)
    }

    func testRefusedUserReportCanBeInspectedRetriedAndDiscardedInTheSameSession() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        await outbox.add(ProblemReport(id: "spike-0001", kind: .spike, detector: .cpu, page: "plan"), device: device)
        service.answers = [400, 400, 400]
        var report = personsReport
        report.attachments = [shot, log]
        let refused = await outbox.deliver(report, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(refused, .refused(id: "mine-00001"))

        let pending = await outbox.pendingUserReports()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.id, "mine-00001")
        XCTAssertEqual(pending.first?.status, .refused)
        XCTAssertEqual(pending.first?.note, "The day starts an hour late")
        let stored = await outbox.userReport(id: "mine-00001")
        XCTAssertEqual(stored?.attachments.count, 2)

        service.answers = [204]
        let retried = await outbox.retry(id: "mine-00001", host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(retried, .sent(id: "mine-00001", omitted: []))
        let afterRetry = await outbox.pendingUserReports()
        XCTAssertEqual(afterRetry, [])

        service.answers = [400, 400]
        let second = ProblemReport(id: "mine-00002", kind: .problem, page: "mail", note: "Still broken")
        let secondRefused = await outbox.deliver(second, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(secondRefused, .refused(id: "mine-00002"))
        let discardedSpike = await outbox.discard(id: "spike-0001")
        XCTAssertFalse(discardedSpike)
        let discardedUser = await outbox.discard(id: "mine-00002")
        XCTAssertTrue(discardedUser)
        let afterDiscard = await outbox.pendingUserReports()
        XCTAssertEqual(afterDiscard, [])
    }

    @MainActor
    func testRefusalToastRetryActionRetriesTheRefusedReportImmediately() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        service.answers = [400, 400]
        let refused = await outbox.deliver(personsReport, device: device, host: "service.test", transport: { service.take($0) })
        XCTAssertEqual(refused, .refused(id: "mine-00001"))

        let toastCenter = ToastCenter { _ in }
        var retryResult: ProblemReportOutbox.Delivery?
        await toastCenter.offerRetry(refused.toastMessage) {
            service.answers = [204]
            retryResult = await outbox.retry(id: refused.id, host: "service.test", transport: { service.take($0) })
        }
        XCTAssertEqual(toastCenter.toast?.message, "Server refused the report")
        XCTAssertEqual(toastCenter.toast?.actionTitle, "Retry")
        XCTAssertEqual(toastCenter.toast?.canUndo, true)

        await toastCenter.performUndo()
        XCTAssertEqual(retryResult, .sent(id: "mine-00001", omitted: []))
        let remaining = await outbox.pendingUserReports()
        XCTAssertEqual(remaining, [])
    }
}
