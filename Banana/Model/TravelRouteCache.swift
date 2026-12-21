import CoreLocation
import Foundation

struct TravelCoordinate: Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct TravelGeocodeKey: Hashable, Sendable {
    let query: String
    let origin: TravelCoordinate
}

enum TravelRouteCacheKey {
    static let nearTermHorizon: TimeInterval = 48 * 3_600
    static let bucketSeconds: TimeInterval = 900

    static func timeBucket(
        for date: Date?,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let date else { return "0" }
        if date.timeIntervalSince(now) <= nearTermHorizon {
            return "t:\(Int(floor(date.timeIntervalSince1970 / bucketSeconds)))"
        }
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let weekday = components.weekday ?? 0
        let quarterHour = (components.hour ?? 0) * 4 + (components.minute ?? 0) / 15
        return "w:\(weekday)-\(quarterHour)"
    }

    static func estimate(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        arrival: Date,
        mode: TransitMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let bucket = timeBucket(for: arrival, relativeTo: now, calendar: calendar)
        return "\(round(origin.latitude * 1e4)),\(round(origin.longitude * 1e4))->"
            + "\(round(destination.latitude * 1e4)),\(round(destination.longitude * 1e4))-"
            + "\(bucket)-\(mode.rawValue)"
    }

    static func groundTime(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        arriveBy: Date?,
        departAt: Date?,
        mode: TransitMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let arrivalBucket = timeBucket(for: arriveBy, relativeTo: now, calendar: calendar)
        let departureBucket = timeBucket(for: departAt, relativeTo: now, calendar: calendar)
        return "g:\(round(origin.latitude * 1e3)),\(round(origin.longitude * 1e3))->"
            + "\(round(destination.latitude * 1e3)),\(round(destination.longitude * 1e3))-"
            + "\(arrivalBucket)-\(departureBucket)-\(mode.rawValue)"
    }
}

@MainActor
final class TravelCoalescingCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let recordedAt: Date
    }

    let maxEntries: Int
    let ttl: TimeInterval?
    private let clock: @MainActor () -> Date
    private var entries: [Key: Entry] = [:]
    private var inFlight: [Key: Task<Value?, Never>] = [:]

    init(
        maxEntries: Int,
        ttl: TimeInterval?,
        clock: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.maxEntries = max(1, maxEntries)
        self.ttl = ttl
        self.clock = clock
    }

    var count: Int { entries.count }

    func cachedValue(for key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        if let ttl, clock().timeIntervalSince(entry.recordedAt) >= ttl {
            entries[key] = nil
            return nil
        }
        return entry.value
    }

    func value(
        for key: Key,
        compute: @escaping @MainActor () async -> Value?
    ) async -> Value? {
        if let hit = cachedValue(for: key) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task<Value?, Never> { @MainActor in
            let computed = await compute()
            if let computed {
                self.entries[key] = Entry(value: computed, recordedAt: self.clock())
                self.prune()
            }
            self.inFlight[key] = nil
            return computed
        }
        inFlight[key] = task
        return await task.value
    }

    private func prune() {
        if let ttl {
            let cutoff = clock().addingTimeInterval(-ttl)
            entries = entries.filter { $0.value.recordedAt >= cutoff }
        }
        if entries.count > maxEntries {
            let overflow = entries.count - maxEntries
            let oldestKeys = entries
                .sorted { $0.value.recordedAt < $1.value.recordedAt }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                entries[key] = nil
            }
        }
    }
}

@MainActor
final class AsyncConcurrencyLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func withPermit<T>(_ operation: @MainActor () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

enum TravelConcurrency {
    @MainActor
    private final class ResultStorage<Output> {
        var values: [Output?]

        init(count: Int) {
            values = Array(repeating: nil, count: count)
        }
    }

    @MainActor
    static func map<Input, Output>(
        _ items: [Input],
        maxConcurrency: Int,
        transform: @escaping @MainActor (Input) async -> Output
    ) async -> [Output] {
        guard !items.isEmpty else { return [] }
        let concurrency = max(1, min(maxConcurrency, items.count))
        let storage = ResultStorage<Output>(count: items.count)
        var nextIndex = 0

        await withTaskGroup(of: Void.self) { group in
            while nextIndex < concurrency {
                let index = nextIndex
                let item = items[index]
                nextIndex += 1
                group.addTask { @MainActor in
                    storage.values[index] = await transform(item)
                }
            }

            while await group.next() != nil {
                if nextIndex < items.count {
                    let index = nextIndex
                    let item = items[index]
                    nextIndex += 1
                    group.addTask { @MainActor in
                        storage.values[index] = await transform(item)
                    }
                }
            }
        }

        return storage.values.compactMap { $0 }
    }
}
