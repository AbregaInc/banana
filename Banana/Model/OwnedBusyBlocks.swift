import Foundation

struct OwnedBusyBlock: Equatable, Sendable {
    let etag: String
    let eventID: String
    let start: Date
    let end: Date
    var content: String? = nil
    var creatorEmail: String? = nil
    var blocksTime = true
    var sources: Set<String> = []
    var inputs: String? = nil
    var updated: Date? = nil
}

enum OwnedBusyBlocks {
    struct MissingVersion: Error {}

    static func collect(_ events: [GoogleEvent], variant: String,
                        into found: inout [String: [OwnedBusyBlock]]) throws {
        for event in events where event.status != "cancelled" {
            guard let id = event.id,
                  let itemID = GoogleBusyBlocks.appItemID(
                    fromPrivateProperties: event.extendedProperties?.private, variant: variant),
                  let span = GoogleCalendarDates.range(of: event)
            else { continue }
            guard let etag = event.etag, !etag.isEmpty else { throw MissingVersion() }
            found[itemID, default: []].append(OwnedBusyBlock(
                etag: etag, eventID: id, start: span.start, end: span.end,
                content: event.summary.map {
                    GoogleBusyBlocks.content(title: $0, start: span.start, end: span.end, isAllDay: span.isAllDay)
                },
                creatorEmail: event.creator?.email,
                blocksTime: event.transparency != "transparent",
                sources: GoogleBusyBlocks.sources(of: event.extendedProperties),
                inputs: event.extendedProperties?.private?[GoogleBusyBlocks.inputsKey],
                updated: event.updated.flatMap(GoogleCalendarDates.parseRFC3339)))
        }
    }

    static func inSharedRead(_ snapshot: GoogleEventSync.Snapshot, variant: String,
                             from start: Date, to end: Date, now: Date,
                             maxAge: TimeInterval = sharedReadTrustAge) -> [String: [OwnedBusyBlock]]? {
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        guard snapshot.covers(start, end), age >= 0, age < maxAge else { return nil }
        var found: [String: [OwnedBusyBlock]] = [:]
        guard (try? collect(snapshot.events, variant: variant, into: &found)) != nil else { return nil }
        return found.compactMapValues { blocks in
            let inside = blocks.filter { $0.end > start && $0.start < end }
            return inside.isEmpty ? nil : inside
        }
    }

    static let sharedReadTrustAge: TimeInterval = 120
}

struct OwnedReadCount: Equatable {
    var read = 0
    var of = 0
}

struct OwnedBlockReadMemory: Codable, Equatable {
    static let verificationInterval: TimeInterval = 6 * 3600

    private var settledAt: [String: Date] = [:]

    func trustsSharedRead(of calendarID: String, now: Date) -> Bool {
        guard let at = settledAt[calendarID] else { return false }
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < Self.verificationInterval
    }

    mutating func liveReadNeededNothing(_ calendarID: String, at now: Date) {
        settledAt[calendarID] = now
    }

    mutating func disturbed(_ calendarID: String) {
        settledAt[calendarID] = nil
    }
}

enum OwnedBlockReads {
    static let answerTrustAge: TimeInterval = 10

    static func sharedReadSettles(calendarID: String, desired: [BusyCopyPlanner.Desired],
                                  shared: [String: [BusyCopyPlanner.Owned]]?,
                                  recorded: [String: BusyCopyPlanner.Recorded],
                                  memory: OwnedBlockReadMemory, now: Date, clearingPast: Bool = false,
                                  keeping isKept: (String) -> Bool = { _ in false }) -> Bool {
        guard let shared, memory.trustsSharedRead(of: calendarID, now: now) else { return false }
        return BusyCopyPlanner.plan(desired: desired, owned: shared, recorded: recorded, now: now,
                                    clearingPast: clearingPast, keeping: isKept)
            .needsNothing(desired: desired, recorded: recorded)
    }

    @MainActor
    static func together<Value: Sendable>(
        _ keys: [String],
        read: @escaping @MainActor (String) async throws -> Value
    ) async -> [String: Result<Value, Error>] {
        let running = keys.map { key in
            (key, Task { @MainActor () -> Result<Value, Error> in
                do { return .success(try await read(key)) } catch { return .failure(error) }
            })
        }
        var answers: [String: Result<Value, Error>] = [:]
        for (key, task) in running { answers[key] = await task.value }
        return answers
    }
}

extension BusyCopyPlanner.CalendarPlan {
    var leavesGoogleAsItIs: Bool { writes.isEmpty && duplicates.isEmpty && unwanted.isEmpty }

    func needsNothing(desired: [BusyCopyPlanner.Desired], recorded: [String: BusyCopyPlanner.Recorded]) -> Bool {
        guard leavesGoogleAsItIs else { return false }
        return matches.allSatisfy { match in
            guard desired.indices.contains(match.index) else { return false }
            let block = desired[match.index]
            let known = recorded[block.ledgerKey]
            return known?.eventID == match.eventID && known?.etag == match.etag
                && known?.fingerprint == block.fingerprint
        }
    }
}
