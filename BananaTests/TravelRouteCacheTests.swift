import CoreLocation
import XCTest

@MainActor
final class TravelRouteCacheTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        let components = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return components.date ?? Date(timeIntervalSince1970: 0)
    }

    func testGeocodingTheSameQueryNearDifferentOriginsKeepsBothResults() async {
        let first = TravelCoordinate(latitude: 10, longitude: 20)
        let second = TravelCoordinate(latitude: 30, longitude: 40)
        let cache = TravelCoalescingCache<TravelGeocodeKey, TravelCoordinate>(maxEntries: 8, ttl: nil)
        for origin in [first, second, first] {
            let key = TravelGeocodeKey(query: "Community hall", origin: origin)
            let location = await cache.value(for: key) { origin }
            XCTAssertEqual(location, origin)
        }
        XCTAssertEqual(cache.count, 2)
    }

    func testNearTermRoutesUseFifteenMinuteTimestampBuckets() {
        let now = date(year: 2026, month: 5, day: 4, hour: 8, minute: 0)
        let home = CLLocationCoordinate2D(latitude: 40.7411, longitude: -74.0018)
        let office = CLLocationCoordinate2D(latitude: 40.7580, longitude: -73.9855)

        let todayFirst = date(year: 2026, month: 5, day: 4, hour: 10, minute: 2)
        let todaySameBucket = date(year: 2026, month: 5, day: 4, hour: 10, minute: 14)
        let todayNextBucket = date(year: 2026, month: 5, day: 4, hour: 10, minute: 16)
        let tomorrowSameTime = date(year: 2026, month: 5, day: 5, hour: 10, minute: 2)

        let key1 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: todayFirst, mode: .transit, now: now, calendar: utcCalendar)
        let key2 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: todaySameBucket, mode: .transit, now: now, calendar: utcCalendar)
        let key3 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: todayNextBucket, mode: .transit, now: now, calendar: utcCalendar)
        let key4 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: tomorrowSameTime, mode: .transit, now: now, calendar: utcCalendar)

        XCTAssertEqual(key1, key2)
        XCTAssertNotEqual(key1, key3)
        XCTAssertNotEqual(key1, key4)
    }

    func testFarHorizonRoutesShareWeekdayAndTimeOfDayBuckets() {
        let now = date(year: 2026, month: 5, day: 4, hour: 8, minute: 0)
        let home = CLLocationCoordinate2D(latitude: 40.7411, longitude: -74.0018)
        let office = CLLocationCoordinate2D(latitude: 40.7580, longitude: -73.9855)

        let weekTwoMonday = date(year: 2026, month: 5, day: 18, hour: 10, minute: 5)
        let weekFiveMonday = date(year: 2026, month: 6, day: 8, hour: 10, minute: 12)
        let weekFiveMondayLaterBucket = date(year: 2026, month: 6, day: 8, hour: 10, minute: 20)
        let weekTwoTuesday = date(year: 2026, month: 5, day: 19, hour: 10, minute: 5)

        let keyMon1 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: weekTwoMonday, mode: .drive, now: now, calendar: utcCalendar)
        let keyMon2 = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: weekFiveMonday, mode: .drive, now: now, calendar: utcCalendar)
        let keyMonLater = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: weekFiveMondayLaterBucket, mode: .drive, now: now, calendar: utcCalendar)
        let keyTue = TravelRouteCacheKey.estimate(
            from: home, to: office, arrival: weekTwoTuesday, mode: .drive, now: now, calendar: utcCalendar)

        XCTAssertEqual(keyMon1, keyMon2)
        XCTAssertNotEqual(keyMon1, keyMonLater)
        XCTAssertNotEqual(keyMon1, keyTue)

        let ground1 = TravelRouteCacheKey.groundTime(
            from: office, to: home, arriveBy: nil, departAt: weekTwoMonday, mode: .drive, now: now, calendar: utcCalendar)
        let ground2 = TravelRouteCacheKey.groundTime(
            from: office, to: home, arriveBy: nil, departAt: weekFiveMonday, mode: .drive, now: now, calendar: utcCalendar)
        let groundArrive = TravelRouteCacheKey.groundTime(
            from: office, to: home, arriveBy: weekTwoMonday, departAt: nil, mode: .drive, now: now, calendar: utcCalendar)

        XCTAssertEqual(ground1, ground2)
        XCTAssertNotEqual(ground1, groundArrive)
    }

    func testRouteCacheRetainsMoreThan128EntriesAndExpiresAfterTTL() async {
        var currentTime = date(year: 2026, month: 5, day: 4, hour: 8, minute: 0)
        let cache = TravelCoalescingCache<String, TimeInterval>(
            maxEntries: 1_024,
            ttl: 3_600,
            clock: { currentTime }
        )

        var computeCalls = 0
        for index in 0..<250 {
            let value = await cache.value(for: "route-\(index)") {
                computeCalls += 1
                return TimeInterval(600 + index)
            }
            XCTAssertEqual(value, TimeInterval(600 + index))
        }

        XCTAssertEqual(cache.count, 250)
        XCTAssertEqual(computeCalls, 250)

        let firstHit = await cache.value(for: "route-0") {
            computeCalls += 1
            return 999
        }
        XCTAssertEqual(firstHit, 600)
        XCTAssertEqual(computeCalls, 250)

        currentTime = currentTime.addingTimeInterval(3_601)
        let expiredRecompute = await cache.value(for: "route-0") {
            computeCalls += 1
            return 720
        }
        XCTAssertEqual(expiredRecompute, 720)
        XCTAssertEqual(computeCalls, 251)
    }

    func testConcurrentRequestsForSameKeyCoalesceIntoSingleCompute() async {
        let routeCache = TravelCoalescingCache<String, TimeInterval>(maxEntries: 1_024, ttl: 3_600)
        let geocodeCache = TravelCoalescingCache<String, TravelCoordinate>(maxEntries: 512, ttl: nil)

        var routeComputes = 0
        let routeResults = await TravelConcurrency.map(Array(0..<8), maxConcurrency: 8) { _ in
            await routeCache.value(for: "shared-route") {
                routeComputes += 1
                try? await Task.sleep(for: .milliseconds(25))
                return 1_260
            }
        }
        XCTAssertEqual(routeComputes, 1)
        XCTAssertEqual(routeResults, Array(repeating: Optional(1_260.0), count: 8))

        var geocodeComputes = 0
        let expectedCoord = TravelCoordinate(latitude: 40.746, longitude: -74.009)
        let geocodeResults = await TravelConcurrency.map(Array(0..<8), maxConcurrency: 8) { _ in
            await geocodeCache.value(for: "Community hall") {
                geocodeComputes += 1
                try? await Task.sleep(for: .milliseconds(25))
                return expectedCoord
            }
        }
        XCTAssertEqual(geocodeComputes, 1)
        XCTAssertEqual(geocodeResults, Array(repeating: Optional(expectedCoord), count: 8))
    }

    func testConcurrencyLimiterCapsSimultaneousExecutions() async {
        let limiter = AsyncConcurrencyLimiter(limit: 4)
        var active = 0
        var peak = 0

        let results = await TravelConcurrency.map(Array(0..<12), maxConcurrency: 12) { index in
            await limiter.withPermit {
                active += 1
                peak = max(peak, active)
                try? await Task.sleep(for: .milliseconds(20))
                active -= 1
                return index * 2
            }
        }

        XCTAssertLessThanOrEqual(peak, 4)
        XCTAssertGreaterThan(peak, 1)
        XCTAssertEqual(results, (0..<12).map { $0 * 2 })
    }

    func testTravelConcurrencyMapBoundsConcurrencyAndPreservesOrder() async {
        var active = 0
        var peak = 0

        let items = Array(0..<16)
        let results = await TravelConcurrency.map(items, maxConcurrency: 4) { index in
            active += 1
            peak = max(peak, active)
            let delayMs = UInt64(max(5, (16 - index) * 2))
            try? await Task.sleep(for: .milliseconds(delayMs))
            active -= 1
            return index * 10
        }

        XCTAssertLessThanOrEqual(peak, 4)
        XCTAssertGreaterThan(peak, 1)
        XCTAssertEqual(results, items.map { $0 * 10 })
    }

    func testNinetyDayRecurringScheduleReusesFarHorizonCacheAndMatchesSequentialOutput() async {
        let now = date(year: 2026, month: 5, day: 4, hour: 8, minute: 0)
        let home = CLLocationCoordinate2D(latitude: 40.7411, longitude: -74.0018)
        let office = CLLocationCoordinate2D(latitude: 40.7580, longitude: -73.9855)
        let gym = CLLocationCoordinate2D(latitude: 40.7460, longitude: -74.0090)

        var days: [[(id: String, arrival: Date, dest: CLLocationCoordinate2D)]] = []
        for offset in 0..<90 {
            guard let day = utcCalendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekday = utcCalendar.component(.weekday, from: day)
            guard (2...6).contains(weekday) else { continue }
            let morning = utcCalendar.date(bySettingHour: 9, minute: 30, second: 0, of: day) ?? day
            let evening = utcCalendar.date(bySettingHour: 18, minute: 0, second: 0, of: day) ?? day
            days.append([
                (id: "d\(offset)-office", arrival: morning, dest: office),
                (id: "d\(offset)-gym", arrival: evening, dest: gym),
            ])
        }

        var sequentialOutput: [(String, TimeInterval)] = []
        for dayMeetings in days {
            for meeting in dayMeetings {
                let duration: TimeInterval = meeting.dest.latitude == office.latitude ? 1_200 : 900
                sequentialOutput.append((meeting.id, duration))
            }
        }

        let cache = TravelCoalescingCache<String, TimeInterval>(
            maxEntries: 1_024,
            ttl: 3_600,
            clock: { now }
        )
        var routeCalls = 0
        let concurrentByDay = await TravelConcurrency.map(days, maxConcurrency: 4) { dayMeetings in
            var legs: [(String, TimeInterval)] = []
            for meeting in dayMeetings {
                let key = TravelRouteCacheKey.estimate(
                    from: home,
                    to: meeting.dest,
                    arrival: meeting.arrival,
                    mode: .transit,
                    now: now,
                    calendar: self.utcCalendar
                )
                let seconds = await cache.value(for: key) {
                    routeCalls += 1
                    try? await Task.sleep(for: .milliseconds(5))
                    return meeting.dest.latitude == office.latitude ? 1_200 : 900
                } ?? 0
                legs.append((meeting.id, seconds))
            }
            return legs
        }
        let concurrentOutput = concurrentByDay.flatMap { $0 }

        XCTAssertEqual(concurrentOutput.map(\.0), sequentialOutput.map(\.0))
        XCTAssertEqual(concurrentOutput.map(\.1), sequentialOutput.map(\.1))
        XCTAssertGreaterThan(sequentialOutput.count, 120)
        XCTAssertLessThan(routeCalls, 20)
    }
}
