import Foundation
#if BANANA_AI && !BANANA_PUBLIC
import CryptoKit
#endif

/// Native descriptors persisted by the Pi extension. Models propose fields; native code validates them.
struct AssistantAction: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case meal, event, note, task, search, navigation }
    struct Food: Codable, Equatable { var name: String; var quantity: String }
    struct Result: Codable, Equatable, Identifiable {
        var id: String; var title: String; var detail: String; var section: String
    }
    var id: String
    var kind: Kind
    var title: String
    var day: String?
    var foods: [Food]?
    var start: String?
    var end: String?
    var isAllDay: Bool?
    var location: String?
    var notes: String?
    var section: String?
    var query: String?
    var results: [Result]?
    var hasMoreResults: Bool? = nil
    var nextCursor: String? = nil
    var sourceRequest: String?
    var mailAccessFingerprint: String?
    var priority: Int? = nil
    var hasTime: Bool? = nil
}

struct AssistantWorkspaceState: Decodable {
    var revision: Int
    var action: AssistantAction?
}

#if BANANA_AI
@MainActor
enum AssistantWorkspace {
    static func prepare(_ fields: [String: Any], operation: String, now: Date = Date()) async throws -> AssistantAction {
        guard UUID(uuidString: operation) != nil,
              let raw = fields["kind"] as? String, let kind = AssistantAction.Kind(rawValue: raw) else {
            throw AssistantFailure(message: "That workspace action is invalid.")
        }
        let data = try JSONSerialization.data(withJSONObject: fields.merging(["id": operation, "title": fields["title"] as? String ?? ""]) { _, new in new })
        var action = try JSONDecoder().decode(AssistantAction.self, from: data)
        action.title = action.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard action.title.count <= 200 else { throw AssistantFailure(message: "Use a shorter title.") }
        switch kind {
        case .meal:
            guard let foods = action.foods, (1...12).contains(foods.count), foods.allSatisfy({
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 120 && !$0.quantity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.quantity.count <= 80
            }) else { throw AssistantFailure(message: "List one to twelve foods with their amounts for review.") }
            action.day = try day(fields, now: now)
            if action.title.isEmpty { action.title = "New meal" }
        case .event:
            guard !action.title.isEmpty else { throw AssistantFailure(message: "Give the event a title.") }
            if let sourceStart = fields["sourceStart"] as? String, let sourceEnd = fields["sourceEnd"] as? String {
                guard let start = AssistantFreeTime.absoluteTime(sourceStart), let end = AssistantFreeTime.absoluteTime(sourceEnd),
                      start > now, end.timeIntervalSince(start) >= 15 * 60, end.timeIntervalSince(start) <= 24 * 3_600,
                      (action.notes?.count ?? 0) <= 2000 else {
                    throw AssistantFailure(message: "The email needs a valid future event range between 15 minutes and one day.")
                }
                action.day = AssistantLocalDay.key(start)
                action.start = start.ISO8601Format()
                action.end = end.ISO8601Format()
                action.isAllDay = false
                break
            }
            let day = try day(fields, now: now)
            let base = try AssistantLocalDay.date(day)
            let allDay = action.isAllDay ?? false
            let duration = fields["durationMinutes"] as? Int ?? 60
            guard (15...1440).contains(duration), (action.location?.count ?? 0) <= 300, (action.notes?.count ?? 0) <= 2000 else {
                throw AssistantFailure(message: "Choose a duration between 15 minutes and one day, and shorter event details.")
            }
            var start = base
            if !allDay {
                guard let time = fields["time"] as? String else { throw AssistantFailure(message: "What time should the event start?") }
                let pieces = time.split(separator: ":", omittingEmptySubsequences: false)
                guard pieces.count == 2, pieces[0].count == 2, pieces[1].count == 2,
                      let hour = Int(pieces[0]), let minute = Int(pieces[1]), (0...23).contains(hour), (0...59).contains(minute),
                      let date = AssistantLocalDay.calendar().date(bySettingHour: hour, minute: minute, second: 0, of: base),
                      AssistantLocalDay.calendar().component(.hour, from: date) == hour,
                      AssistantLocalDay.calendar().component(.minute, from: date) == minute else {
                    throw AssistantFailure(message: "Use a valid local start time in HH:mm format.")
                }
                start = date
                // An omitted day means the next occurrence of this clock time.
                // Explicit dates (including today) retain the user's choice.
                if fields["day"] == nil && fields["relativeDay"] == nil && start <= now {
                    guard let next = AssistantLocalDay.calendar().nextDate(after: now,
                        matching: DateComponents(hour: hour, minute: minute, second: 0),
                        matchingPolicy: .nextTime) else {
                        throw AssistantFailure(message: "Choose a date for this event.")
                    }
                    start = next
                }
            }
            let end = allDay ? AssistantLocalDay.calendar().date(byAdding: .day, value: 1, to: base)! : start.addingTimeInterval(Double(duration) * 60)
            action.day = AssistantLocalDay.key(start); action.start = start.ISO8601Format(); action.end = end.ISO8601Format(); action.isAllDay = allDay
        case .note:
            let text = (action.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 4000 else { throw AssistantFailure(message: "A note needs between 1 and 4,000 characters.") }
            action.notes = text
            action.title = "New note"
        case .task:
            guard !action.title.isEmpty else { throw AssistantFailure(message: "Give the reminder a title.") }
            guard (action.notes?.count ?? 0) <= 2000 else { throw AssistantFailure(message: "Use shorter notes.") }
            let priority = fields["priority"] as? Int ?? 0
            guard [0, 1, 5, 9].contains(priority) else {
                throw AssistantFailure(message: "Choose priority 0 (none), 1 (high), 5 (medium), or 9 (low).")
            }
            action.priority = priority == 0 ? nil : priority
            let explicitDay = (fields["day"] as? String ?? fields["relativeDay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let time = fields["time"] as? String {
                let dayKey = try day(fields, now: now)
                let base = try AssistantLocalDay.date(dayKey)
                let pieces = time.split(separator: ":", omittingEmptySubsequences: false)
                guard pieces.count == 2, pieces[0].count == 2, pieces[1].count == 2,
                      let hour = Int(pieces[0]), let minute = Int(pieces[1]),
                      (0...23).contains(hour), (0...59).contains(minute),
                      let date = AssistantLocalDay.calendar().date(bySettingHour: hour, minute: minute, second: 0, of: base) else {
                    throw AssistantFailure(message: "Use a valid local time in HH:mm format.")
                }
                action.day = dayKey
                action.start = date.ISO8601Format()
                action.hasTime = true
            } else if let explicitDay, !explicitDay.isEmpty {
                let dayKey = try day(fields, now: now)
                let base = try AssistantLocalDay.date(dayKey)
                action.day = dayKey
                action.start = base.ISO8601Format()
                action.hasTime = false
            } else {
                action.day = nil
                action.start = nil
                action.hasTime = false
            }
        case .navigation:
            guard let raw = action.section, let section = AppSection(rawValue: raw) else { throw AssistantFailure(message: "Choose a Banana page to open.") }
            if section == .mail, !ModuleStore.shared.includes(.email) {
                throw AssistantFailure(message: "Email is unavailable in this build or is turned off.")
            }
            action.title = section.title
        case .search:
            let query = (action.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 120 else { throw AssistantFailure(message: "Enter a short search phrase.") }
            action.query = query; action.title = "Results for “\(query)”"
            if action.section == AppSection.plan.rawValue {
                let found = calendarSearch(query)
                action.results = found.results
                action.hasMoreResults = found.hasMore ? true : nil
            } else {
                let found = await search(query)
                action.results = found.results
                action.hasMoreResults = found.hasMore ? true : nil
            }
        }
        return action
    }

    private static func day(_ fields: [String: Any], now: Date) throws -> String {
        let requested = fields["day"] as? String ?? fields["relativeDay"] as? String ?? "today"
        switch requested {
        case "today": return AssistantLocalDay.key(now)
        case "tomorrow": return AssistantLocalDay.key(AssistantLocalDay.calendar().date(byAdding: .day, value: 1, to: now)!)
        case "yesterday": return AssistantLocalDay.key(AssistantLocalDay.calendar().date(byAdding: .day, value: -1, to: now)!)
        default:
            // Weekday names and other day words resolve natively; the model never computes a date.
            let key = AssistantLocalDay.key(requested, now: now, calendar: AssistantLocalDay.calendar())
            _ = try AssistantLocalDay.date(key)
            return key
        }
    }

    #if BANANA_MODULE_FOOD
    static func mealItems(_ action: AssistantAction) -> [ResolvedFoodItem] {
        (action.foods ?? []).map { food in
            let input = ExtractedFoodItem(name: food.name, quantityPhrase: food.quantity,
                estimatedCalories: 0, estimatedProteinGrams: 0, estimatedCarbGrams: 0, estimatedFatGrams: 0)
            var resolved = FoodTextExtractor.resolve(input, learned: WellnessStore.shared.learnedLookup())
            // An unknown food has editable blanks, not an asserted zero-calorie estimate.
            if resolved.source == .aiEstimate { resolved.source = .manual; resolved.confidence = 0 }
            return resolved
        }
    }
    #endif

    #if BANANA_MODULE_FOOD
    static func routedState(_ section: AppSection, itemID: String?, from state: ShellState, meals: [MealEntry]) -> ShellState {
        routedState(section, itemID: itemID, from: state, mealDay: { id in meals.first(where: { $0.id == id })?.date })
    }
    #endif

    /// Where an item opens. `mealDay` finds the day of a meal (only a build with Food has any).
    static func routedState(_ section: AppSection, itemID: String?, from state: ShellState, mealDay: (UUID) -> Date?) -> ShellState {
        var result = state
        if let itemID {
            let pieces = itemID.split(separator: ":", maxSplits: 1).map(String.init)
            if pieces.count == 2, let id = UUID(uuidString: pieces[1]) {
                if section == .notes, pieces[0] == "note" { result.notes = [id] }
                if section == .library, pieces[0] == "podcast" { result.library = [id] }
                if section == .workouts, pieces[0] == "workout" { result.workouts = [.workout("s-\(id.uuidString)")] }
                if section == .nutrition, pieces[0] == "meal", let day = mealDay(id) {
                    result.nutritionDay = day
                    result.nutritionSection = "food"
                }
            }
        }
        return result
    }

    #if !BANANA_PUBLIC
    static var mailAccessFingerprint: String? {
        guard ModuleStore.shared.includes(.email), let scope = FeatureAccessStore.shared.mailContext else { return nil }
        return SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func readyMail(_ scope: String) async throws -> MailLiveSource {
        guard let session = await MailApplication.shared.readySession(),
              let source = session.source as? MailLiveSource,
              ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email isn’t ready. Open Email and try again.")
        }
        return source
    }

    private static func readyMailSession() async throws -> (source: MailLiveSource, scope: String, fingerprint: String) {
        guard let scope = FeatureAccessStore.shared.mailContext, let fingerprint = mailAccessFingerprint else {
            throw AssistantFailure(message: "Connect Email before reading the mailbox.")
        }
        return (try await readyMail(scope), scope, fingerprint)
    }

    static func searchMail(_ fields: [String: Any], operation: String) async throws -> AssistantAction {
        guard UUID(uuidString: operation) != nil else { throw AssistantFailure(message: "Email search couldn’t start.") }
        let request = try AssistantMailQuery.ListRequest.parseSearch(fields)
        let (source, scope, fingerprint) = try await readyMailSession()
        let response = try await source.assistantSearchMail(request)
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try the search again.")
        }
        let results = response.rows.map { row in
            let displayPerson = MailLiveSource.displayPerson(for: row, mailbox: request.mailbox)
            let formattedDate = Date(timeIntervalSince1970: Double(row.lastDate) / 1000).formatted(date: .abbreviated, time: .omitted)
            return AssistantAction.Result(id: "mail:" + MailConversationID(account: row.account, thread: row.thread).text,
                title: row.subject.isEmpty ? "(No subject)" : row.subject,
                detail: displayPerson.isEmpty ? formattedDate : "\(displayPerson) · \(formattedDate)",
                section: AppSection.mail.rawValue)
        }
        var action = AssistantAction(id: operation, kind: .search, title: "Email results on this device",
            section: AppSection.mail.rawValue, query: request.summaryDescription, results: results,
            mailAccessFingerprint: fingerprint)
        action.hasMoreResults = response.hasMore
        action.nextCursor = response.nextCursor
        return action
    }

    static func readMailThread(_ fields: [String: Any]) async throws -> String {
        let request = try AssistantMailQuery.ThreadRequest.parse(fields)
        let (source, scope, _) = try await readyMailSession()
        let evidence = try await source.assistantThreadEvidence(request)
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try the search again.")
        }
        return String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
    }

    static func readMailInbox(_ fields: [String: Any]) async throws -> String {
        let request = try AssistantMailQuery.ListRequest.parseInbox(fields)
        let (source, scope, _) = try await readyMailSession()
        let evidence = try await source.assistantListMail(request)
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        return String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
    }

    static func readMailInbox(unread: Bool) async throws -> String {
        try await readMailInbox(unread ? ["unread": true] : [:])
    }

    static func readMailAttachments(_ fields: [String: Any]) async throws -> String {
        let request = try AssistantMailQuery.AttachmentRequest.parse(fields)
        let (source, scope, _) = try await readyMailSession()
        let evidence = try await source.assistantAttachmentEvidence(request)
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        return String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
    }
    #endif

    static func open(_ section: AppSection, itemID: String? = nil, mailQuery: String? = nil) {
        guard section != .mail || ModuleStore.shared.includes(.email) else { return }
        let shell = ShellNavigation.shared
        #if BANANA_MODULE_FOOD
        shell.state = routedState(section, itemID: itemID, from: shell.state, meals: WellnessStore.shared.meals)
        #else
        shell.state = routedState(section, itemID: itemID, from: shell.state, mealDay: { _ in nil })
        #endif
        if section == .plan, let itemID, itemID.hasPrefix("plan:"),
           let occurrence = OccurrenceStore.shared.occurrences.first(where: { $0.id == String(itemID.dropFirst(5)) }) {
            let route = occurrence.meeting?.eventID.flatMap(GoogleCalendarIDs.rawEventRoute(from:))
            PlanOpenRequests.shared.pending = .init(calendarID: route?.calendarID, eventID: route?.eventID, start: occurrence.start)
        }
        #if !BANANA_PUBLIC
        if section == .mail, let mailQuery, FeatureAccessStore.shared.mailContext != nil,
           let session = MailApplication.shared.session {
            let scope = MailScope(place: .search(mailQuery))
            if let itemID, itemID.hasPrefix("mail:"),
               let conversation = MailConversationID(text: String(itemID.dropFirst(5))),
               session.source.accounts.contains(where: { $0.id == conversation.account && $0.state == .connected }) {
                ShellMailOpener.open(conversation, scope: scope)
            } else if itemID == nil {
                session.switchTo(scope)
            }
        }
        #endif
        #if os(iOS)
        if PageChrome.shared.showAssistant {
            PageChrome.shared.assistantDestination = section
            PageChrome.shared.showAssistant = false
            return
        }
        #endif
        NotificationCenter.default.post(name: .assistantOpenSection, object: section.rawValue)
    }

    private static func calendarSearch(_ query: String) -> (results: [AssistantAction.Result], hasMore: Bool) {
        let matches = ShellSearch.matchingPlanOccurrences(query, limit: 7)
        let results = matches.prefix(6).map { occurrence in
            let date = occurrence.hasScheduledTime && occurrence.behavior != .allDay
                ? occurrence.start.formatted(date: .abbreviated, time: .shortened)
                : occurrence.start.formatted(date: .abbreviated, time: .omitted)
            return AssistantAction.Result(id: "plan:\(occurrence.id)", title: occurrence.title,
                                          detail: date, section: AppSection.plan.rawValue)
        }
        return (Array(results), matches.count > 6)
    }

    private static func search(_ query: String) async -> (results: [AssistantAction.Result], hasMore: Bool) {
        var results: [AssistantAction.Result] = []
        var counts: [AppSection: Int] = [:]
        var hasMore = false
        func add(_ id: String, _ title: String, _ detail: String, _ section: AppSection, matched: Bool = false) {
            guard matched || (title + " " + detail).localizedStandardContains(query) else { return }
            guard results.count < 30, counts[section, default: 0] < 6 else {
                hasMore = true
                return
            }
            counts[section, default: 0] += 1
            results.append(.init(id: id, title: title, detail: String(detail.prefix(240)), section: section.rawValue))
        }
        #if BANANA_MODULE_NOTES
        let matchingNotes = await VoiceNoteStore.shared.searchResults(query, limit: 7)
        if matchingNotes.count > 6 { hasMore = true }
        for note in matchingNotes.prefix(6) {
            let text = note.transcript ?? ""; add("note:\(note.id)", note.displayTitle, text, .notes, matched: true)
        }
        #endif
        #if BANANA_MODULE_FOOD
        for meal in WellnessStore.shared.meals.sorted(by: { $0.date > $1.date }) {
            // A result is named by what it is ("Chicken grain bowl, Greek yogurt"), not by its kind.
            let foods = meal.items.map(\.name).joined(separator: ", ")
            add("meal:\(meal.id)", meal.name.isEmpty ? foods : meal.name,
                meal.date.formatted(.dateTime.month(.abbreviated).day()) + " · \(Int(meal.totals.calories.rounded())) kcal"
                    + (meal.name.isEmpty ? "" : " · " + foods), .nutrition)
        }
        #endif
        #if BANANA_MODULE_WORKOUTS
        for workout in FitnessStore.shared.summaries {
            add("workout:\(workout.id)", workout.activity, workout.start.formatted(), .workouts)
        }
        #endif
        for routine in RoutineStore.shared.routines { add("routine:\(routine.id)", routine.name, "Routine", .routines) }
        #if BANANA_MODULE_PODCASTS
        for podcast in WakeCoordinator.shared.library.podcasts { add("podcast:\(podcast.id)", podcast.title, "Podcast", .library) }
        #endif
        for occurrence in OccurrenceStore.shared.occurrences { add("plan:\(occurrence.id)", occurrence.title, occurrence.start.formatted(), .plan) }
        for section in AppSection.macSidebar { add("page:\(section.id)", section.title, "Banana page", section) }
        return (results, hasMore)
    }
}

#endif

extension Notification.Name {
    static let assistantOpenSection = Notification.Name("banana.assistant.open-section")
}
