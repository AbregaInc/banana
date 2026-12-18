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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("problem-reports-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private final class FakeService: @unchecked Sendable {
        private let lock = NSLock()
        var answers: [Int?] = []
        private(set) var ids: [String] = []
        func take(_ request: URLRequest) -> Int? {
            lock.lock(); defer { lock.unlock() }
            if let body = request.httpBody, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                ids.append(json["id"] as? String ?? "?")
            }
            return answers.isEmpty ? 204 : answers.removeFirst()
        }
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

    func testRefusedAsNotOursIsNotSentAgain() async throws {
        let outbox = ProblemReportOutbox(folder: folder())
        let service = FakeService()
        service.answers = [400]
        await outbox.add(ProblemReport(id: "bad-00001", kind: .problem, page: "plan"), device: device)
        _ = await outbox.send(host: "service.test", transport: { service.take($0) }, automatic: true)?.value
        let waiting = await outbox.waiting()
        XCTAssertEqual(waiting, [])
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

        let reporterURL = SourceTree.root.appendingPathComponent("Banana/Model/ProblemReports/ProblemReporter.swift")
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
}
