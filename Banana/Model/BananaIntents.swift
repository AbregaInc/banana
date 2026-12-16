#if os(iOS)
import AppIntents
import Foundation

struct WhatsNextIntent: AppIntent {
    static var title: LocalizedStringResource = "What's Next"
    static var description = IntentDescription("The next thing coming up on your Banana timeline.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = OccurrenceStore.shared
        await store.recomputeIfStale()
        guard let next = store.next() else {
            return .result(dialog: "Nothing else on your schedule today.")
        }
        let when = next.start.formatted(.dateTime.hour().minute())
        return .result(dialog: "\(when) — \(next.title)")
    }
}

struct DaySummaryIntent: AppIntent {
    static var title: LocalizedStringResource = "What's On"
    static var description = IntentDescription("Everything scheduled on a given day.")
    static var openAppWhenRun = false

    @Parameter(title: "Day", kind: .date)
    var day: Date?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = OccurrenceStore.shared
        await store.recomputeIfStale()
        let target = day ?? Date()
        let items = store.occurrences(on: target)
        let dayName = target.formatted(.dateTime.weekday(.wide).month().day())

        guard !items.isEmpty else {
            return .result(dialog: "Nothing scheduled for \(dayName).")
        }
        let lines = items.prefix(8).map {
            "\($0.start.formatted(.dateTime.hour().minute())) \($0.title)"
        }.joined(separator: ", ")
        let more = items.count > 8 ? ", and \(items.count - 8) more" : ""
        return .result(dialog: "\(dayName): \(lines)\(more).")
    }
}

struct CreateTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Task"
    static var description = IntentDescription("Add a task to Banana, optionally at a set time.")
    static var openAppWhenRun = false

    @Parameter(title: "Task")
    var taskTitle: String

    @Parameter(title: "When", kind: .dateTime)
    var due: Date?

    @Parameter(title: "Minutes to reserve", default: 30)
    var durationMinutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$taskTitle) at \(\.$due) for \(\.$durationMinutes) minutes")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = OccurrenceStore.shared
        let hasTime = due != nil
        let when = due ?? Calendar.current.startOfDay(for: Date())

        let spoken = hasTime
            ? "Add “\(taskTitle)” at \(when.formatted(.dateTime.weekday().hour().minute()))?"
            : "Add “\(taskTitle)” for today?"
        try await requestConfirmation(actionName: .add, dialog: IntentDialog(stringLiteral: spoken))

        do {
            _ = try await store.createTask(
                title: taskTitle,
                due: when,
                hasTime: hasTime,
                durationMinutes: durationMinutes
            )
        } catch {
            return .result(dialog: "Couldn't add that — \(error.localizedDescription)")
        }
        return .result(dialog: "Added “\(taskTitle)”.")
    }
}

struct RoutineEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Routine"
    static var defaultQuery = RoutineEntityQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct RoutineEntityQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [RoutineEntity] {
        RoutineStore.shared.routines
            .filter { identifiers.contains($0.id.uuidString) }
            .map { RoutineEntity(id: $0.id.uuidString, name: $0.name) }
    }

    @MainActor
    func suggestedEntities() async throws -> [RoutineEntity] {
        RoutineStore.shared.routines.filter(\.enabled).map { RoutineEntity(id: $0.id.uuidString, name: $0.name) }
    }
}

#if BANANA_MODULE_PODCASTS
struct StartRoutineIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Start Routine"
    static var description = IntentDescription("Start one of your Banana routines now: it plays what the routine plays.")
    static var openAppWhenRun = false

    @Parameter(title: "Routine")
    var routine: RoutineEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Start \(\.$routine)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let found = RoutineStore.shared.routines.first(where: { $0.id.uuidString == routine.id }) else {
            return .result(dialog: "That routine isn\u{2019}t in Banana any more.")
        }
        let wake = WakeCoordinator.shared
        await wake.library.whenLoaded()
        guard let summary = RoutineStart.summary(of: found, library: wake.library) else {
            return .result(dialog: "\(found.name) has nothing to play yet. Add a show or music to it in Banana.")
        }
        RoutineStart.start(found, library: wake.library, player: wake.player, music: wake.music)
        return .result(dialog: "Started \(found.name). \(summary).")
    }
}
#endif

struct CompleteTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Complete Task"
    static var description = IntentDescription("Tick a Banana task off.")
    static var openAppWhenRun = false

    @Parameter(title: "Task")
    var task: BananaTaskEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Complete \(\.$task)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await requestConfirmation(
            actionName: .do,
            dialog: IntentDialog(stringLiteral: "Mark “\(task.title)” done?")
        )
        let failure = OccurrenceStore.shared.completeTaskNow(reminderID: task.id)
        return .result(dialog: IntentDialog(stringLiteral: TaskTicks.completedDialog(title: task.title, failure: failure)))
    }
}

struct BananaTaskEntity: AppEntity {
    let id: String
    let title: String
    let due: Date?

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Task"
    static var defaultQuery = BananaTaskQuery()

    var displayRepresentation: DisplayRepresentation {
        guard let due else { return DisplayRepresentation(title: "\(title)") }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(due.formatted(.dateTime.weekday().hour().minute()))"
        )
    }
}

struct BananaTaskQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [BananaTaskEntity] {
        await openTasks().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [BananaTaskEntity] {
        let needle = string.lowercased()
        return await openTasks().filter { $0.title.lowercased().contains(needle) }
    }

    @MainActor
    func suggestedEntities() async throws -> [BananaTaskEntity] {
        Array(await openTasks().prefix(10))
    }

    @MainActor
    private func openTasks() async -> [BananaTaskEntity] {
        let store = OccurrenceStore.shared
        await store.recomputeIfStale()
        return store.occurrences
            .filter { $0.behavior == .task && !$0.completed && $0.reminderID != nil }
            .sorted { $0.start < $1.start }
            .compactMap { occ in
                occ.reminderID.map {
                    BananaTaskEntity(id: $0, title: occ.title, due: occ.hasScheduledTime ? occ.start : nil)
                }
            }
    }
}
#endif
