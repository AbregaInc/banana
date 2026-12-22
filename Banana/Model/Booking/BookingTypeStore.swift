import Combine
import Foundation

struct BookingTypeEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var type: BookingType
    var editedAt: Date
    var unsent: Bool = false
    var held: Bool = false
    var madeInZone: String?

    init(id: String, type: BookingType, editedAt: Date, unsent: Bool = false, held: Bool = false, madeInZone: String? = nil) {
        self.id = id
        self.type = type
        self.editedAt = editedAt
        self.unsent = unsent
        self.held = held
        self.madeInZone = madeInZone
    }

    private enum CodingKeys: String, CodingKey { case id, type, editedAt, unsent, held, madeInZone }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(BookingType.self, forKey: .type)
        editedAt = try c.decode(Date.self, forKey: .editedAt)
        unsent = try c.decodeIfPresent(Bool.self, forKey: .unsent) ?? false
        held = try c.decodeIfPresent(Bool.self, forKey: .held) ?? false
        madeInZone = try c.decodeIfPresent(String.self, forKey: .madeInZone)
    }
}

@MainActor
protocol BookingTypeSyncSource: AnyObject {
    var syncTypes: [String: BookingTypeEntry] { get }
    func applySynced(_ id: String, _ type: BookingType) -> Bool
    func removeSynced(_ ids: [String])
    func pullCompleted()
}

@MainActor
final class BookingTypeStore: ObservableObject, BookingTypeSyncSource {
    static let shared: BookingTypeStore = {
        let store = BookingTypeStore(directory: AppSupport.directory)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--booking-preview") || arguments.contains("--booking-fixture") { store.injectPreview() }
        #endif
        return store
    }()
    static let syncType = "plan.bookingType"
    static let defaultID = "default"

    @Published private(set) var entries: [BookingTypeEntry] = []
    private(set) var pulled = false

    private let file: URL
    var report: (_ changed: [String], _ deleted: [String]) -> Void = { changed, deleted in
        SyncReport.changed(BookingTypeStore.syncType, changed)
        SyncReport.deleted(BookingTypeStore.syncType, deleted)
    }
    var now: () -> Date = Date.init

    init(directory: URL) {
        file = directory.appending(path: "booking-types.json")
        load()
    }

    var types: [BookingTypeEntry] {
        entries.sorted { ($0.type.order, $0.type.title, $0.id) < ($1.type.order, $1.type.title, $1.id) }
    }

    func entry(_ id: String) -> BookingTypeEntry? { entries.first { $0.id == id } }

    func openedBooking(zone: String = BookingType.deviceZone()) {
        guard entries.isEmpty else { return }
        entries = [BookingTypeEntry(id: Self.defaultID, type: .standard(zone: zone), editedAt: now(), unsent: true,
                                    madeInZone: zone)]
        save()
    }

    @discardableResult
    func add(_ type: BookingType) -> String {
        var type = type
        type.slug = BookingSlug.make(from: type.title, taken: Set(entries.map(\.type.slug)))
        type.order = (entries.map(\.type.order).max() ?? -1) + 1
        let id = UUID().uuidString.lowercased()
        entries.append(BookingTypeEntry(id: id, type: type, editedAt: now()))
        sendDefaultIfUnsent()
        save()
        report([id], [])
        return id
    }

    func update(_ id: String, _ change: (inout BookingType) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var type = entries[index].type
        let slug = type.slug
        change(&type)
        type.slug = slug
        guard type != entries[index].type else { return }
        entries[index].type = type
        entries[index].editedAt = now()
        if entries[index].unsent && !pulled {
            entries[index].held = true
            save()
            return
        }
        entries[index].unsent = false
        entries[index].held = false
        save()
        report([id], [])
    }

    @discardableResult
    func updateIfValid(_ id: String, to type: BookingType) -> Bool {
        guard type.canSave else { return false }
        update(id) { $0 = type }
        return true
    }

    func remove(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let gone = entries.remove(at: index)
        save()
        if !gone.unsent { report([], [id]) }
    }

    func restore(_ entry: BookingTypeEntry) {
        guard self.entry(entry.id) == nil else { return }
        var entry = entry
        entry.editedAt = now()
        entries.append(entry)
        save()
        if !entry.unsent { report([entry.id], []) }
    }

    private func sendDefaultIfUnsent() {
        guard let index = entries.firstIndex(where: \.unsent) else { return }
        entries[index].editedAt = now()
        guard pulled else { entries[index].held = true; return }
        entries[index].unsent = false
        entries[index].held = false
        report([entries[index].id], [])
    }

    var syncTypes: [String: BookingTypeEntry] {
        Dictionary(entries.filter { !$0.unsent }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func applySynced(_ id: String, _ type: BookingType) -> Bool {
        entries.removeAll { $0.unsent && !$0.held && $0.id != id }
        var keptOwn = false
        if let index = entries.firstIndex(where: { $0.id == id }) {
            if entries[index].held {
                let base = BookingType.standard(zone: entries[index].madeInZone ?? entries[index].type.timeZone)
                entries[index].type = Self.overlay(entries[index].type, changedFrom: base, onto: type)
                keptOwn = entries[index].type != type
            } else {
                entries[index].type = type
            }
            entries[index].unsent = false
            entries[index].held = false
        } else {
            entries.append(BookingTypeEntry(id: id, type: type, editedAt: now()))
        }
        save()
        return keptOwn
    }

    func pullCompleted() {
        pulled = true
        let held = entries.indices.filter { entries[$0].held }
        guard !held.isEmpty else { return }
        for index in held {
            entries[index].unsent = false
            entries[index].held = false
        }
        save()
        report(held.map { entries[$0].id }, [])
    }

    static func overlay(_ local: BookingType, changedFrom base: BookingType, onto incoming: BookingType) -> BookingType {
        guard let mine = try? CanonicalJSON.fields(of: local), let theirs = try? CanonicalJSON.fields(of: base),
              var merged = try? CanonicalJSON.fields(of: incoming) else { return local }
        for key in Set(mine.keys).union(theirs.keys) where mine[key] != theirs[key] {
            merged[key] = mine[key] ?? .null
        }
        return (try? SyncShape.fields.decode(BookingType.self, from: merged)) ?? local
    }

    func removeSynced(_ ids: [String]) {
        let gone = Set(ids)
        guard entries.contains(where: { gone.contains($0.id) }) else { return }
        entries.removeAll { gone.contains($0.id) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([BookingTypeEntry].self, from: data) else { return }
        entries = saved
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
    }

    #if DEBUG
    func injectPreview(zone: String = BookingType.deviceZone()) {
        var intro = BookingType.standard(zone: zone)
        intro.title = "Intro call"
        intro.slug = "intro-call"
        intro.minutes = 15
        intro.order = 1
        intro.locations = [BookingPlace(kind: .zoom, url: "https://us02web.zoom.us/j/1234567890"), BookingPlace(kind: .phoneHostCalls)]
        var coffee = BookingType.standard(zone: zone)
        coffee.title = "Coffee"
        coffee.slug = "coffee"
        coffee.minutes = 45
        coffee.order = 2
        coffee.active = false
        coffee.locations = [BookingPlace(kind: .inPerson, address: "Blue Bottle, 160 Berry St, Brooklyn")]
        var office = BookingType.standard(zone: zone)
        office.title = "Office hours"
        office.slug = "office-hours"
        office.minutes = 30
        office.order = 3
        var kickoff = BookingType.standard(zone: zone)
        kickoff.title = "Project kickoff"
        kickoff.slug = "project-kickoff"
        kickoff.minutes = 60
        kickoff.order = 4
        entries = [BookingTypeEntry(id: Self.defaultID, type: .standard(zone: zone), editedAt: now()),
                   BookingTypeEntry(id: "intro", type: intro, editedAt: now()),
                   BookingTypeEntry(id: "coffee", type: coffee, editedAt: now()),
                   BookingTypeEntry(id: "office", type: office, editedAt: now()),
                   BookingTypeEntry(id: "kickoff", type: kickoff, editedAt: now())]
        report = { _, _ in }
    }
    #endif
}
