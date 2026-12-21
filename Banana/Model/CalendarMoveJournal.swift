import Foundation

struct CalendarMoveIntent: Codable, Equatable, Identifiable, Sendable {
    enum Scope: String, Codable, Sendable { case occurrence, series, following }
    let id: UUID
    let eventID: String
    let title: String
    let originalStart: Date
    let originalEnd: Date?
    let destination: Date
    let scope: Scope
    let createdAt: Date
    var prepared: PreparedMove?
    var alsoFrom: [Date]?
    var refusal: String?

    var followingSeriesID: String { id.uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    enum Basis: Equatable {
        case from(Date)
        case applied
        case conflict
    }

    func basis(currentStart: Date) -> Basis {
        func near(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 1 }
        if near(currentStart, destination) { return .applied }
        if near(currentStart, originalStart) { return .from(originalStart) }
        if let earlier = (alsoFrom ?? []).first(where: { near(currentStart, $0) }) { return .from(earlier) }
        return .conflict
    }

    func superseding(_ earlier: CalendarMoveIntent) -> CalendarMoveIntent {
        var next = self
        let carried = (earlier.alsoFrom ?? []) + [earlier.destination, earlier.originalStart] + (alsoFrom ?? [])
        next.alsoFrom = carried.reduce(into: [Date]()) { kept, date in
            if !kept.contains(date) && date != originalStart { kept.append(date) }
        }
        return next
    }

    struct PreparedMove: Codable, Equatable, Sendable {
        let accountEmail: String
        let calendarID: String
        let eventID: String
        let expectedETag: String
        let destinationStart: Date
        let destinationEnd: Date
        let isAllDay: Bool
        let timeZoneID: String?
        let notifyGuests: Bool
        var following: Following? = nil

        struct Following: Codable, Equatable, Sendable {
            let seriesID: String
            let series: Data
            let linesBefore: [String]
            let linesAfter: [String]
        }

        enum Reconciliation: Equatable { case alreadyApplied, sendIfUnchanged, conflict }
        func reconcile(start: Date, end: Date, etag: String?) -> Reconciliation {
            if start == destinationStart && end == destinationEnd { return .alreadyApplied }
            return etag == expectedETag ? .sendIfUnchanged : .conflict
        }
    }

    init(id: UUID = UUID(), eventID: String, title: String, originalStart: Date,
         originalEnd: Date?, destination: Date, scope: Scope, createdAt: Date = Date()) {
        self.id = id
        self.eventID = eventID
        self.title = title
        self.originalStart = originalStart
        self.originalEnd = originalEnd
        self.destination = destination
        self.scope = scope
        self.createdAt = createdAt
        self.prepared = nil
        self.alsoFrom = nil
        self.refusal = nil
    }
}

actor CalendarMoveJournal {
    enum JournalError: Error, LocalizedError {
        case conflictingIntent, malformedRecord(String)
        var errorDescription: String? {
            switch self {
            case .conflictingIntent: return "A different calendar move already uses this recovery identifier."
            case .malformedRecord(let name): return "Calendar move recovery could not read \(name). The original file has been preserved."
            }
        }
    }

    private let directory: URL
    init(directory: URL) {
        self.directory = directory.appending(path: "pending-calendar-moves", directoryHint: .isDirectory)
    }

    private func url(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString).appendingPathExtension("json")
    }

    private func read(_ file: URL) throws -> CalendarMoveIntent {
        let data = try Data(contentsOf: file)
        guard let intent = try? JSONDecoder().decode(CalendarMoveIntent.self, from: data),
              file.deletingPathExtension().lastPathComponent == intent.id.uuidString,
              !intent.eventID.isEmpty else {
            throw JournalError.malformedRecord(file.lastPathComponent)
        }
        return intent
    }

    func enqueue(_ intent: CalendarMoveIntent) throws {
        guard !intent.eventID.isEmpty else { throw JournalError.malformedRecord(intent.id.uuidString) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = url(intent.id)
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            guard try read(file) == intent else { throw JournalError.conflictingIntent }
            return
        }
        try JSONEncoder().encode(intent).write(to: file, options: .atomic)
    }

    func prepare(_ id: UUID, mutation: CalendarMoveIntent.PreparedMove) throws -> CalendarMoveIntent {
        let file = url(id)
        var intent = try read(file)
        if let existing = intent.prepared {
            guard existing == mutation else { throw JournalError.conflictingIntent }
            return intent
        }
        intent.prepared = mutation
        try JSONEncoder().encode(intent).write(to: file, options: .atomic)
        return intent
    }

    func replace(_ intent: CalendarMoveIntent) throws {
        let file = url(intent.id)
        _ = try read(file)
        try JSONEncoder().encode(intent).write(to: file, options: .atomic)
    }

    func reprepare(_ id: UUID, mutation: CalendarMoveIntent.PreparedMove) throws -> CalendarMoveIntent {
        let file = url(id)
        var intent = try read(file)
        intent.prepared = mutation
        try JSONEncoder().encode(intent).write(to: file, options: .atomic)
        return intent
    }

    func pending() throws -> [CalendarMoveIntent] {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        let entries = try files.filter { $0.pathExtension == "json" }.map(read)
        return entries.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }
    }

    func acknowledge(_ id: UUID) throws {
        let file = url(id)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        _ = try read(file)
        try FileManager.default.removeItem(at: file)
    }
}
