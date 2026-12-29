import XCTest

final class MailOvernightDraftWindowTests: XCTestCase {
    func testRepeatedMemoryStopsShareTheFirstTurnAcrossEligibleAccounts() throws {
        let night = MailDraftNight(start: at(5, 22), end: at(6, 6))
        for count in 2...7 {
            let accounts = (0..<count).map { "mailbox-\($0)" }
            for capacity in 0..<count {
                var data: Data?
                var starts = [String]()
                var completed = [String: Int]()
                for _ in 0..<(count * 2) {
                    let rotation = MailOvernightAccountRotation.resume(data, night: night)
                    let order = rotation.order(accounts)
                    XCTAssertEqual(order.sorted(), accounts)
                    starts.append(try XCTUnwrap(order.first))
                    for account in order.prefix(capacity) { completed[account, default: 0] += 1 }
                    data = try XCTUnwrap(rotation.afterMemoryPause(count: count))
                }
                XCTAssertEqual(starts, accounts + accounts)
                for account in accounts { XCTAssertEqual(completed[account, default: 0], capacity * 2) }
            }
        }
    }

    func testOvernightRotationResumesOnlyForTheSameNightAndCurrentMembership() throws {
        let night = MailDraftNight(start: at(5, 22), end: at(6, 6))
        let nextNight = MailDraftNight(start: at(6, 22), end: at(7, 6))
        let first = MailOvernightAccountRotation.resume(Data([0]), night: night)
        let data = try XCTUnwrap(first.afterMemoryPause(count: 4))
        let next = MailOvernightAccountRotation.resume(data, night: night)
        let accounts = ["one", "three", "four"]
        XCTAssertEqual(first.order(accounts), accounts)
        XCTAssertEqual(next.order(accounts), ["three", "four", "one"])
        XCTAssertEqual(next.order(["four"]), ["four"])
        XCTAssertEqual(next.order([]), [])
        XCTAssertNil(next.afterMemoryPause(count: 1))
        XCTAssertEqual(MailOvernightAccountRotation.resume(data, night: nextNight).order(accounts), accounts)
    }

    func testAbstentionAndMissingRecipientAreNotReportedAsNoReplyNeeded() {
        let tally = MailOvernightTally(ruleSkipped: 1, abstained: 2, noRecipient: 1)
        XCTAssertEqual(tally.line(account: "mail", model: "local"), "mail: rule skipped 1 · model abstained 2 · no recipient 1 · local")
    }

    func testDeclinesAreVisibleWithoutClaimingAnOwnerQuestionOrAWrite() throws {
        let start = at(5, 22)
        let quiet = MailOvernightRunSummary(finishedAt: at(5, 23), drafted: 0, notNeeded: 2, needsOwner: 0,
                                            failed: 0, errors: [], nightStart: start)
        let old = try JSONDecoder().decode(MailOvernightRunSummary.self, from: JSONEncoder().encode(quiet))
        XCTAssertNil(old.skipped)
        XCTAssertNil(old.statusText)
        var decline = quiet
        decline.notNeeded = 0
        decline.skipped = 1
        XCTAssertTrue(decline.hasActivity)
        XCTAssertEqual(decline.statusText, "Overnight drafting: 1 skipped")
        let next = decline.accumulating(decline).accumulating(old)
        XCTAssertEqual(next.skipped, 2)
        XCTAssertEqual(next.notNeeded, 2)
        XCTAssertEqual(next.needsOwner, 0)
        XCTAssertEqual(next.statusText, "Overnight drafting: 2 skipped")
        XCTAssertEqual(try JSONDecoder().decode(MailOvernightRunSummary.self, from: JSONEncoder().encode(next)), next)
        var later = quiet
        later.nightStart = at(6, 22)
        XCTAssertEqual(later.accumulating(next), later)
        XCTAssertFalse(decline.preservesDismissal(of: nil))
        XCTAssertTrue(decline.preservesDismissal(of: next))
        XCTAssertTrue(quiet.preservesDismissal(of: next))
        XCTAssertFalse(later.preservesDismissal(of: next))
        var actionable = decline
        actionable.drafted = 1
        XCTAssertFalse(actionable.preservesDismissal(of: next))
        var failed = decline
        failed.errors = ["Couldn’t list mail"]
        XCTAssertFalse(failed.preservesDismissal(of: next))
        XCTAssertEqual(failed.statusText, "Overnight drafting failed · Couldn’t list mail")
        var paused = decline
        paused.memoryDeferred = true
        XCTAssertFalse(paused.preservesDismissal(of: next))
        XCTAssertEqual(paused.statusText, "Overnight drafting: paused for memory · 1 skipped")
        let counts = MailOvernightTally(notNeeded: 4, ruleSkipped: 3, ruleAbstained: 5, abstained: 2, noRecipient: 1)
        XCTAssertEqual(counts.noReply, 7)
        XCTAssertEqual(counts.skipped, 8)
    }

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    func testNightSpansMidnightAndStopsAtSix() throws {
        XCTAssertNil(MailDraftNight.current(at: at(2, 21, 59), calendar: calendar))
        let night = try XCTUnwrap(MailDraftNight.current(at: at(2, 22), calendar: calendar))
        XCTAssertEqual(night.start, at(2, 22))
        XCTAssertEqual(night.end, at(3, 6))
        XCTAssertEqual(MailDraftNight.current(at: at(3, 5, 59), calendar: calendar)?.start, night.start)
        XCTAssertNil(MailDraftNight.current(at: at(3, 6), calendar: calendar))
        let transition = try XCTUnwrap(MailDraftNight.current(at: at(1, 3), calendar: calendar))
        XCTAssertEqual(transition.end.timeIntervalSince(transition.start), 9 * 3600)
    }

    func testLaterArrivalAfterAnEmptyScanAndRestart() throws {
        let bedtime = try XCTUnwrap(MailDraftNight.current(at: at(4, 22), calendar: calendar))
        var scan = MailOvernightScan.resume(nil, night: bedtime)
        scan.before = nil
        let later = try XCTUnwrap(MailDraftNight.current(at: at(5, 1), calendar: calendar))
        scan = .resume(try JSONEncoder().encode(scan), night: later)
        XCTAssertNil(scan.before)
        let first = MailMessageID(account: "noor@plan.example", message: "m1")
        let reply = MailMessageID(account: first.account, message: "m2")
        XCTAssertTrue(scan.processed.insert(first).inserted)
        scan.before = MailOrderKey(group: 0, sortKey: 20, tie: 5)
        let resumed = MailOvernightScan.resume(try JSONEncoder().encode(scan), night: later)
        XCTAssertEqual(resumed.before, scan.before)
        XCTAssertTrue(resumed.processed.contains(first))
        XCTAssertFalse(resumed.processed.contains(reply))
        let tomorrow = try XCTUnwrap(MailDraftNight.current(at: at(5, 23), calendar: calendar))
        let newNight = MailOvernightScan.resume(try JSONEncoder().encode(scan), night: tomorrow)
        XCTAssertTrue(newNight.processed.isEmpty)
        XCTAssertNil(newNight.before)
    }

    func testOvernightDraftPreferencesAreEnabledByDefaultAndPersistPerAccount() throws {
        let suite = "overnight-prefs-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var prefs = MailOvernightDraftPreferences.read(from: defaults)
        XCTAssertTrue(prefs.enabled)
        XCTAssertTrue(prefs.isEnabled(for: "noor@plan.example"))
        XCTAssertEqual(prefs.enabledAccounts(from: ["b@plan.example", "A@plan.example", "b@plan.example"]),
                       ["a@plan.example", "b@plan.example"])

        prefs.setEnabled(false)
        prefs.save(to: defaults)
        XCTAssertFalse(MailOvernightDraftPreferences.read(from: defaults).enabled)
        XCTAssertEqual(MailOvernightDraftPreferences.read(from: defaults).enabledAccounts(from: ["a@plan.example", "b@plan.example"]), [])

        prefs = MailOvernightDraftPreferences.read(from: defaults)
        prefs.setEnabled(true)
        prefs.setEnabled(false, account: "A@plan.example")
        prefs.save(to: defaults)
        let persisted = MailOvernightDraftPreferences.read(from: defaults)
        XCTAssertTrue(persisted.enabled)
        XCTAssertFalse(persisted.isEnabled(for: "a@plan.example"))
        XCTAssertTrue(persisted.isEnabled(for: "b@plan.example"))
        XCTAssertEqual(persisted.enabledAccounts(from: ["a@plan.example", "b@plan.example"]), ["b@plan.example"])

        var reenabled = persisted
        reenabled.setEnabled(false)
        reenabled.setEnabled(true, account: "a@plan.example")
        XCTAssertTrue(reenabled.enabled)
        XCTAssertTrue(reenabled.isEnabled(for: "a@plan.example"))
        XCTAssertEqual(reenabled.enabledAccounts(from: ["a@plan.example", "b@plan.example"]),
                       ["a@plan.example", "b@plan.example"])
    }

    func testLaterQuietPassPreservesResultsOnlyForSameNight() throws {
        let night = at(5, 22)
        let early = MailOvernightRunSummary(finishedAt: at(5, 23), drafted: 1, notNeeded: 2, needsOwner: 1, failed: 1,
                                            errors: ["timeout"], nightStart: night)
        let quiet = MailOvernightRunSummary(finishedAt: at(6, 4), drafted: 0, notNeeded: 1, needsOwner: 0, failed: 0,
                                            errors: [], nightStart: night)
        let combined = quiet.accumulating(early)
        XCTAssertEqual(combined.finishedAt, quiet.finishedAt)
        XCTAssertEqual(combined.notNeeded, 3)
        XCTAssertEqual(combined.statusText, "Overnight drafts: 1 draft · 1 needs review")
        XCTAssertTrue(combined.errors.isEmpty)
        var next = quiet
        next.nightStart = at(6, 22)
        XCTAssertEqual(next.accumulating(combined), next)
        var legacy = early
        legacy.nightStart = nil
        XCTAssertEqual(quiet.accumulating(legacy), quiet)
        var paused = quiet
        paused.memoryDeferred = true
        paused.notNeeded = 0
        XCTAssertTrue(paused.hasActivity)
        XCTAssertTrue(paused.statusText?.contains("paused for memory") == true)
        XCTAssertNil(quiet.accumulating(paused).statusText)
    }

    func testHistoricalReviewCountsDoNotMasqueradeAsPendingQuestions() {
        var summary = MailOvernightRunSummary(finishedAt: at(5, 23), drafted: 0, notNeeded: 0, needsOwner: 5, failed: 0, errors: [])
        XCTAssertNil(summary.deliveryStatusText)
        summary.failed = 1
        XCTAssertEqual(summary.deliveryStatusText, "Overnight drafting: 1 failed")
        XCTAssertEqual(summary.needsOwner, 5)
    }

    func testOvernightRunSummaryFormatsCountsAndFailures() throws {
        let finished = at(5, 2, 15)
        let quiet = MailOvernightRunSummary(finishedAt: finished, drafted: 0, notNeeded: 3, needsOwner: 0, failed: 0, errors: [])
        XCTAssertTrue(quiet.hasActivity)
        XCTAssertFalse(quiet.hasFailures)
        XCTAssertNil(quiet.statusText)

        let drafted = MailOvernightRunSummary(finishedAt: finished, drafted: 2, notNeeded: 1, needsOwner: 1, failed: 0, errors: [])
        XCTAssertFalse(drafted.hasFailures)
        XCTAssertEqual(drafted.statusText, "Overnight drafts: 2 drafts · 1 needs review")

        let failed = MailOvernightRunSummary(finishedAt: finished, drafted: 1, notNeeded: 0, needsOwner: 0, failed: 1, errors: ["noor@plan.example: NSURLErrorDomain -1001"])
        XCTAssertTrue(failed.hasFailures)
        XCTAssertEqual(failed.statusText, "Overnight drafting: 1 draft · 1 failed")

        let listError = MailOvernightRunSummary(finishedAt: finished, drafted: 0, notNeeded: 0, needsOwner: 0, failed: 0, errors: ["noor@plan.example: couldn’t list mail (NSURLErrorDomain -1009)"])
        XCTAssertTrue(listError.hasActivity)
        XCTAssertTrue(listError.hasFailures)
        XCTAssertEqual(listError.statusText, "Overnight drafting failed · noor@plan.example: couldn’t list mail (NSURLErrorDomain -1009)")

        let encoded = try JSONEncoder().encode(failed)
        XCTAssertEqual(try JSONDecoder().decode(MailOvernightRunSummary.self, from: encoded), failed)
    }
}
