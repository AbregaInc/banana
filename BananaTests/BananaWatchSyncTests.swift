import XCTest

@MainActor
final class BananaWatchSyncTests: XCTestCase {
    private func makeChannel(id: String, email: String = "noor@plan.example", calendarID: String,
                             resourceID: String? = nil) -> BananaService.Channel {
        BananaService.Channel(
            id: id,
            email: email,
            calendarId: calendarID,
            resourceId: resourceID ?? "res-\(id)",
            status: "live",
            expiresAt: nil
        )
    }

    private func makeOpenedChannel(id: String) -> BananaService.OpenedChannel {
        BananaService.OpenedChannel(
            id: id,
            token: "tok-\(id)",
            address: "https://service.example/v1/google/notify",
            ttlSeconds: 604_800
        )
    }

    func testTwentyCalendarsWithTwentyReplacedChannelsRunAtLeastThreeTimesFasterWithinConcurrencyBound() async {
        let email = "noor@plan.example"
        let count = 20
        let bound = BananaService.watchSyncConcurrency
        let openItems = (0..<count).map { (email: email, calendarID: "cal-\($0)") }
        var replaced: [String: [BananaService.Channel]] = [:]
        for index in 0..<count {
            let calID = "cal-\(index)"
            replaced["\(email)\n\(calID)"] = [makeChannel(id: "old-\(index)", email: email, calendarID: calID)]
        }

        let delay = Duration.milliseconds(10)
        let expiration = Date(timeIntervalSince1970: 1_800_000_000)

        func run(maxConcurrency: Int) async -> (elapsed: Duration, summary: BananaService.WatchSyncSummary,
                                                peakGoogle: Int, peakService: Int) {
            var activeGoogle = 0
            var peakGoogle = 0
            var activeService = 0
            var peakService = 0
            let clock = ContinuousClock()
            var summary = BananaService.WatchSyncSummary(opened: 0, failed: 0, newlyUnwatchable: [], failedDescriptions: [])
            let elapsed = await clock.measure {
                summary = await BananaService.executeWatchPlan(
                    open: openItems,
                    close: [],
                    replaced: replaced,
                    maxConcurrency: maxConcurrency,
                    openChannel: { _, calendarID in
                        activeService += 1
                        peakService = max(peakService, activeService)
                        try? await Task.sleep(for: delay)
                        activeService -= 1
                        return self.makeOpenedChannel(id: "new-\(calendarID)")
                    },
                    openWatch: { _, _, channel in
                        activeGoogle += 1
                        peakGoogle = max(peakGoogle, activeGoogle)
                        try? await Task.sleep(for: delay)
                        activeGoogle -= 1
                        return .opened(resourceID: "res-\(channel.id)", expiration: expiration)
                    },
                    confirmChannel: { _, _, _ in
                        activeService += 1
                        peakService = max(peakService, activeService)
                        try? await Task.sleep(for: delay)
                        activeService -= 1
                        return true
                    },
                    closeWatch: { _, _, _ in
                        activeGoogle += 1
                        peakGoogle = max(peakGoogle, activeGoogle)
                        try? await Task.sleep(for: delay)
                        activeGoogle -= 1
                    },
                    deleteChannel: { _ in
                        activeService += 1
                        peakService = max(peakService, activeService)
                        try? await Task.sleep(for: delay)
                        activeService -= 1
                    }
                )
            }
            return (elapsed, summary, peakGoogle, peakService)
        }

        let sequential = await run(maxConcurrency: 1)
        let concurrent = await run(maxConcurrency: bound)

        XCTAssertEqual(sequential.summary.opened, count)
        XCTAssertEqual(concurrent.summary.opened, count)
        XCTAssertEqual(concurrent.summary.failed, 0)
        XCTAssertEqual(concurrent.summary.newlyUnwatchable, [])
        XCTAssertLessThanOrEqual(concurrent.peakGoogle, bound)
        XCTAssertLessThanOrEqual(concurrent.peakService, bound)
        XCTAssertGreaterThan(concurrent.peakGoogle, 1)
        XCTAssertGreaterThan(concurrent.peakService, 1)

        let sequentialSeconds = Double(sequential.elapsed.components.seconds)
            + Double(sequential.elapsed.components.attoseconds) / 1e18
        let concurrentSeconds = Double(concurrent.elapsed.components.seconds)
            + Double(concurrent.elapsed.components.attoseconds) / 1e18
        XCTAssertGreaterThanOrEqual(sequentialSeconds / max(concurrentSeconds, 0.0001), 3.0)
    }

    func testReplacedChannelsStayOpenWhenOpenWatchOrConfirmFailsAndCloseOnlyAfterConfirmSucceeds() async {
        let email = "noor@plan.example"
        let expiration = Date(timeIntervalSince1970: 1_800_000_000)
        let openItems: [(email: String, calendarID: String)] = [
            (email: email, calendarID: "ok-cal"),
            (email: email, calendarID: "watch-fail-cal"),
            (email: email, calendarID: "unsupported-cal"),
            (email: email, calendarID: "confirm-fail-cal"),
            (email: email, calendarID: "open-channel-fail-cal"),
        ]
        let replaced: [String: [BananaService.Channel]] = [
            "\(email)\nok-cal": [makeChannel(id: "old-ok", email: email, calendarID: "ok-cal")],
            "\(email)\nwatch-fail-cal": [makeChannel(id: "old-watch-fail", email: email, calendarID: "watch-fail-cal")],
            "\(email)\nunsupported-cal": [makeChannel(id: "old-unsupported", email: email, calendarID: "unsupported-cal")],
            "\(email)\nconfirm-fail-cal": [makeChannel(id: "old-confirm-fail", email: email, calendarID: "confirm-fail-cal")],
            "\(email)\nopen-channel-fail-cal": [makeChannel(id: "old-open-fail", email: email, calendarID: "open-channel-fail-cal")],
        ]

        var events: [String] = []
        var closedWatchIDs: [String] = []
        var deletedChannelIDs: [String] = []

        let summary = await BananaService.executeWatchPlan(
            open: openItems,
            close: [],
            replaced: replaced,
            maxConcurrency: 4,
            openChannel: { _, calendarID in
                events.append("openChannel:\(calendarID)")
                if calendarID == "open-channel-fail-cal" { return nil }
                return self.makeOpenedChannel(id: "new-\(calendarID)")
            },
            openWatch: { calendarID, _, channel in
                events.append("openWatch:\(calendarID)")
                switch calendarID {
                case "watch-fail-cal":
                    return .failed("network timeout")
                case "unsupported-cal":
                    return .unsupported
                default:
                    return .opened(resourceID: "res-\(channel.id)", expiration: expiration)
                }
            },
            confirmChannel: { id, _, _ in
                events.append("confirmChannel:\(id)")
                return id != "new-confirm-fail-cal"
            },
            closeWatch: { channelID, _, _ in
                events.append("closeWatch:\(channelID)")
                closedWatchIDs.append(channelID)
            },
            deleteChannel: { channelID in
                events.append("deleteChannel:\(channelID)")
                deletedChannelIDs.append(channelID)
            }
        )

        XCTAssertEqual(summary.opened, 1)
        XCTAssertEqual(summary.failed, 2)
        XCTAssertEqual(summary.newlyUnwatchable, ["unsupported-cal"])
        XCTAssertEqual(summary.failedDescriptions, ["network timeout"])

        XCTAssertEqual(closedWatchIDs, ["old-ok"])
        XCTAssertEqual(Set(deletedChannelIDs), ["old-ok", "new-watch-fail-cal", "new-unsupported-cal"])
        XCTAssertFalse(deletedChannelIDs.contains("old-watch-fail"))
        XCTAssertFalse(deletedChannelIDs.contains("old-unsupported"))
        XCTAssertFalse(deletedChannelIDs.contains("old-confirm-fail"))
        XCTAssertFalse(deletedChannelIDs.contains("old-open-fail"))

        let confirmIndex = events.firstIndex(of: "confirmChannel:new-ok-cal")
        let closeWatchIndex = events.firstIndex(of: "closeWatch:old-ok")
        let deleteOldIndex = events.firstIndex(of: "deleteChannel:old-ok")
        XCTAssertNotNil(confirmIndex)
        XCTAssertNotNil(closeWatchIndex)
        XCTAssertNotNil(deleteOldIndex)
        if let confirmIndex, let closeWatchIndex, let deleteOldIndex {
            XCTAssertLessThan(confirmIndex, closeWatchIndex)
            XCTAssertLessThan(confirmIndex, deleteOldIndex)
        }
    }

    func testUnneededChannelsCloseBeforeNewChannelsOpen() async {
        let email = "noor@plan.example"
        let unneeded = [
            makeChannel(id: "stale-1", email: email, calendarID: "stale-cal-1"),
            makeChannel(id: "stale-2", email: email, calendarID: "stale-cal-2"),
        ]
        var order: [String] = []

        let summary = await BananaService.executeWatchPlan(
            open: [(email: email, calendarID: "fresh-cal")],
            close: unneeded,
            replaced: [:],
            maxConcurrency: 4,
            openChannel: { _, calendarID in
                order.append("open:\(calendarID)")
                return self.makeOpenedChannel(id: "new-\(calendarID)")
            },
            openWatch: { _, _, channel in
                .opened(resourceID: "res-\(channel.id)", expiration: Date(timeIntervalSince1970: 1_800_000_000))
            },
            confirmChannel: { _, _, _ in true },
            closeWatch: { channelID, _, _ in
                try? await Task.sleep(for: .milliseconds(5))
                order.append("closeWatch:\(channelID)")
            },
            deleteChannel: { channelID in
                try? await Task.sleep(for: .milliseconds(5))
                order.append("deleteChannel:\(channelID)")
            }
        )

        XCTAssertEqual(summary.opened, 1)
        let firstOpenIndex = order.firstIndex(of: "open:fresh-cal")
        XCTAssertNotNil(firstOpenIndex)
        if let firstOpenIndex {
            for id in ["stale-1", "stale-2"] {
                XCTAssertLessThan(order.firstIndex(of: "closeWatch:\(id)") ?? Int.max, firstOpenIndex)
                XCTAssertLessThan(order.firstIndex(of: "deleteChannel:\(id)") ?? Int.max, firstOpenIndex)
            }
        }
    }

    func testCloseChannelRunsGoogleStopAndServiceDeleteInParallel() async {
        let channel = makeChannel(id: "chan-1", calendarID: "cal-1", resourceID: "res-1")
        var googleStarted = false
        var serviceStarted = false
        var googleContinuation: CheckedContinuation<Void, Never>?
        var serviceContinuation: CheckedContinuation<Void, Never>?
        var bothStarted: CheckedContinuation<Void, Never>?

        let task = Task { @MainActor in
            await BananaService.closeChannel(
                channel,
                closeWatch: { _, _, _ in
                    googleStarted = true
                    if serviceStarted {
                        bothStarted?.resume()
                        bothStarted = nil
                    }
                    await withCheckedContinuation { googleContinuation = $0 }
                },
                deleteChannel: { _ in
                    serviceStarted = true
                    if googleStarted {
                        bothStarted?.resume()
                        bothStarted = nil
                    }
                    await withCheckedContinuation { serviceContinuation = $0 }
                }
            )
        }

        if !(googleStarted && serviceStarted) {
            await withCheckedContinuation { bothStarted = $0 }
        }
        XCTAssertTrue(googleStarted)
        XCTAssertTrue(serviceStarted)

        googleContinuation?.resume()
        serviceContinuation?.resume()
        await task.value
    }

    func testServerCalendarsAndRequiresCloudCalendarRunConcurrentlyWithinBound() async {
        let wanted = Dictionary(uniqueKeysWithValues: (0..<10).map { ("user\($0)@plan.example", ["cal-\($0)"]) })
        var activeSend = 0
        var peakSend = 0
        var sentEmails: Set<String> = []

        await BananaService.syncServerCalendars(wanted, maxConcurrency: 4) { email, _ in
            activeSend += 1
            peakSend = max(peakSend, activeSend)
            try? await Task.sleep(for: .milliseconds(10))
            sentEmails.insert(email)
            activeSend -= 1
        }
        XCTAssertEqual(sentEmails.count, 10)
        XCTAssertLessThanOrEqual(peakSend, 4)
        XCTAssertGreaterThan(peakSend, 1)

        var activeCheck = 0
        var peakCheck = 0
        let noneRequired = await BananaService.anyAccountRequiresCloudCalendar(Array(wanted.keys), maxConcurrency: 4) { _ in
            activeCheck += 1
            peakCheck = max(peakCheck, activeCheck)
            try? await Task.sleep(for: .milliseconds(10))
            activeCheck -= 1
            return false
        }
        XCTAssertFalse(noneRequired)
        XCTAssertLessThanOrEqual(peakCheck, 4)
        XCTAssertGreaterThan(peakCheck, 1)

        let oneRequired = await BananaService.anyAccountRequiresCloudCalendar(["a@plan.example", "b@plan.example"], maxConcurrency: 4) { email in
            email == "b@plan.example"
        }
        XCTAssertTrue(oneRequired)

        let nilTreatedAsRequired = await BananaService.anyAccountRequiresCloudCalendar(["a@plan.example", "b@plan.example"], maxConcurrency: 4) { email in
            email == "a@plan.example" ? false : nil
        }
        XCTAssertTrue(nilTreatedAsRequired)
    }

    func testGoogleSignInResetsWorkingBeforeBackgroundWatchSyncFinishes() async {
        var working = false
        var watchStarted = false
        var watchFinished = false
        var releaseWatch: CheckedContinuation<Void, Never>?
        var backgroundTask: Task<Void, Never>?

        await BananaService.completeGoogleSignIn(
            setWorking: { working = $0 },
            signIn: {
                XCTAssertTrue(working)
                return true
            },
            startWatchSync: {
                backgroundTask = Task { @MainActor in
                    watchStarted = true
                    await withCheckedContinuation { releaseWatch = $0 }
                    watchFinished = true
                }
            }
        )

        XCTAssertFalse(working)
        XCTAssertFalse(watchFinished)

        while !watchStarted {
            await Task.yield()
        }
        XCTAssertFalse(working)
        XCTAssertFalse(watchFinished)

        releaseWatch?.resume()
        await backgroundTask?.value
        XCTAssertTrue(watchFinished)
    }

    func testFinishSignedInPassRefreshesBookingsWithoutWaitingForWatchSync() async {
        var registered = false
        var watchSyncStarted = false
        var watchSyncFinished = false
        var bookingsStarted = false
        var bookingsFinished = false
        var releaseWatchSync: CheckedContinuation<Void, Never>?
        var bookingsDone: CheckedContinuation<Void, Never>?

        let passTask = Task { @MainActor in
            await BananaService.finishSignedInPass(
                registerDevice: {
                    registered = true
                },
                sendWatchLists: {
                    watchSyncStarted = true
                    await withCheckedContinuation { releaseWatchSync = $0 }
                    watchSyncFinished = true
                },
                refreshBookings: {
                    bookingsStarted = true
                    XCTAssertTrue(registered)
                    bookingsFinished = true
                    bookingsDone?.resume()
                    bookingsDone = nil
                }
            )
        }

        if !bookingsFinished {
            await withCheckedContinuation { bookingsDone = $0 }
        }
        while !watchSyncStarted {
            await Task.yield()
        }
        XCTAssertTrue(bookingsStarted)
        XCTAssertTrue(bookingsFinished)
        XCTAssertFalse(watchSyncFinished)

        releaseWatchSync?.resume()
        await passTask.value
        XCTAssertTrue(watchSyncFinished)
    }
}
