import Foundation
#if BANANA_AI && !BANANA_PUBLIC
import CryptoKit
#endif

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
            guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Food is unavailable for this account.") }
            guard let foods = action.foods, (1...12).contains(foods.count), foods.allSatisfy({
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 120 && !$0.quantity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.quantity.count <= 80
            }) else { throw AssistantFailure(message: "List one to twelve foods with their amounts for review.") }
            action.day = try day(fields, now: now)
            if action.title.isEmpty { action.title = "New meal" }
        case .mealUpdate:
            #if BANANA_MODULE_FOOD
            guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Food is unavailable for this account.") }
            await WellnessStore.shared.whenLoaded()
            let mealAction = ((fields["action"] as? String) ?? "update").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["update", "delete"].contains(mealAction) else {
                throw AssistantFailure(message: "Choose update or delete for a meal.")
            }
            let targetID = (fields["mealId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetTitle = ((fields["mealTitle"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetDayKey = (fields["day"] as? String).map { AssistantLocalDay.key($0, now: now, calendar: AssistantLocalDay.calendar()) }
            let meals = WellnessStore.shared.meals
            let matchedMeal: MealEntry
            if let targetID, let uuid = UUID(uuidString: targetID), let exact = meals.first(where: { $0.id == uuid }) {
                matchedMeal = exact
            } else {
                let candidates = meals.filter { meal in
                    if let targetDayKey, AssistantLocalDay.key(meal.date) != targetDayKey { return false }
                    if let targetTitle, !targetTitle.isEmpty {
                        let foodNames = meal.items.map(\.name).joined(separator: " ")
                        return meal.name.localizedCaseInsensitiveContains(targetTitle)
                            || foodNames.localizedCaseInsensitiveContains(targetTitle)
                    }
                    return true
                }
                guard !candidates.isEmpty else {
                    throw AssistantFailure(message: "Couldn’t find that logged meal.")
                }
                if candidates.count > 1 {
                    let exact = targetTitle.map { q in candidates.filter { $0.name.caseInsensitiveCompare(q) == .orderedSame } } ?? []
                    if exact.count == 1 {
                        matchedMeal = exact[0]
                    } else {
                        let choices = candidates.prefix(4).map { m in
                            let label = m.name.isEmpty ? (m.items.first?.name ?? "Meal") : m.name
                            return "\(label) (\(m.date.formatted(date: .abbreviated, time: .shortened)))"
                        }.joined(separator: "; ")
                        throw AssistantFailure(message: "Multiple logged meals match: \(choices). Specify which meal.")
                    }
                } else {
                    matchedMeal = candidates[0]
                }
            }
            action.targetMealID = matchedMeal.id.uuidString
            action.mealAction = mealAction
            action.day = AssistantLocalDay.key(matchedMeal.date)
            if mealAction == "delete" {
                let fallback = matchedMeal.items.map(\.name).joined(separator: ", ")
                action.title = matchedMeal.name.isEmpty ? (fallback.isEmpty ? "Meal" : fallback) : matchedMeal.name
                action.foods = matchedMeal.items.map { AssistantAction.Food(name: $0.name, quantity: $0.serving) }
            } else {
                let newTitle = (fields["newTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                action.title = (newTitle?.isEmpty == false ? newTitle! : (matchedMeal.name.isEmpty ? "Updated meal" : matchedMeal.name))
                if let foods = action.foods, !foods.isEmpty {
                    guard (1...12).contains(foods.count) else {
                        throw AssistantFailure(message: "List one to twelve foods with their amounts.")
                    }
                } else {
                    action.foods = matchedMeal.items.map { AssistantAction.Food(name: $0.name, quantity: $0.serving) }
                }
            }
            #else
            throw AssistantFailure(message: "Food is not enabled in this build.")
            #endif
        case .event:
            guard !action.title.isEmpty else { throw AssistantFailure(message: "Give the event a title.") }
            if let calQuery = (fields["calendar"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !calQuery.isEmpty {
                let writable = OccurrenceStore.shared.writableEventCalendars.map { (id: $0.id, title: $0.title) }
                if !writable.isEmpty {
                    guard let matched = AssistantCalendarQuery.resolveCalendar(named: calQuery, in: writable) else {
                        let names = writable.prefix(5).map(\.title).joined(separator: ", ")
                        throw AssistantFailure(message: "Couldn’t find writable calendar “\(calQuery)”." + (names.isEmpty ? "" : " Available calendars: \(names)."))
                    }
                    action.calendarID = matched.id
                    action.calendarTitle = matched.title
                } else {
                    action.calendarTitle = calQuery
                }
            }
            if let guestEmails = try parseEmailAddresses(fields["guests"]) {
                guard guestEmails.count <= 25 else {
                    throw AssistantFailure(message: "Invite up to 25 guests on a calendar draft.")
                }
                action.guests = guestEmails.isEmpty ? nil : guestEmails
            }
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
                if let spec = try AssistantCalendarRecurrence.parse(fields, start: start, isAllDay: false, now: now, calendar: AssistantLocalDay.calendar()) {
                    action.recurrenceRule = spec.rrule
                    action.recurrenceSummary = spec.summary
                }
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
                start = try parseLocalTime(time, on: base)
                if fields["day"] == nil && fields["relativeDay"] == nil && start <= now {
                    let cal = AssistantLocalDay.calendar()
                    let comps = cal.dateComponents([.hour, .minute], from: start)
                    guard let next = cal.nextDate(after: now,
                        matching: DateComponents(hour: comps.hour, minute: comps.minute, second: 0),
                        matchingPolicy: .nextTime) else {
                        throw AssistantFailure(message: "Choose a date for this event.")
                    }
                    start = next
                }
            }
            let end = allDay ? AssistantLocalDay.calendar().date(byAdding: .day, value: 1, to: base)! : start.addingTimeInterval(Double(duration) * 60)
            action.day = AssistantLocalDay.key(start); action.start = start.ISO8601Format(); action.end = end.ISO8601Format(); action.isAllDay = allDay
            if let spec = try AssistantCalendarRecurrence.parse(fields, start: start, isAllDay: allDay, now: now, calendar: AssistantLocalDay.calendar()) {
                action.recurrenceRule = spec.rrule
                action.recurrenceSummary = spec.summary
            }
        case .eventUpdate:
            let (_, live) = try await resolveLiveCalendarEvent(fields, now: now)
            guard live.canEditPersonal else {
                throw AssistantFailure(message: "This calendar event is on a read-only calendar and cannot be edited.")
            }
            guard live.canEdit else {
                throw AssistantFailure(message: "“\(live.title)” was organized by someone else, so only its organizer can edit its details or time.")
            }
            let newTitle = (fields["newTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let newTitle {
                guard !newTitle.isEmpty, newTitle.count <= 200 else {
                    throw AssistantFailure(message: "Use an event title between 1 and 200 characters.")
                }
            }
            let cal = AssistantLocalDay.calendar()
            let newAllDay = (fields["newIsAllDay"] as? Bool) ?? live.isAllDay
            let rawDay = (fields["newDay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTime = (fields["newTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let newDuration = fields["newDurationMinutes"] as? Int
            if let newDuration, !(15...1440).contains(newDuration) {
                throw AssistantFailure(message: "Choose a duration between 15 minutes and one day.")
            }
            var updatedStart = live.start
            var updatedEnd = live.end
            let existingDuration = max(15 * 60, live.end.timeIntervalSince(live.start))
            if let rawDay, !rawDay.isEmpty {
                let resolvedKey = AssistantLocalDay.key(rawDay, now: now, calendar: cal)
                let baseDay = try AssistantLocalDay.date(resolvedKey, calendar: cal)
                if newAllDay {
                    updatedStart = baseDay
                } else if let rawTime, !rawTime.isEmpty {
                    updatedStart = try parseLocalTime(rawTime, on: baseDay)
                } else {
                    let comps = cal.dateComponents([.hour, .minute], from: live.start)
                    updatedStart = cal.date(bySettingHour: comps.hour ?? 9, minute: comps.minute ?? 0, second: 0, of: baseDay) ?? baseDay
                }
            } else if let rawTime, !rawTime.isEmpty {
                guard !newAllDay else {
                    throw AssistantFailure(message: "All-day events do not use a start clock time.")
                }
                updatedStart = try parseLocalTime(rawTime, on: cal.startOfDay(for: live.start))
            } else if newAllDay != live.isAllDay {
                updatedStart = cal.startOfDay(for: live.start)
            }
            if newAllDay {
                let dayCount = max(1, Int(ceil(existingDuration / 86_400)))
                updatedEnd = cal.date(byAdding: .day, value: dayCount, to: cal.startOfDay(for: updatedStart)) ?? updatedStart.addingTimeInterval(86_400)
            } else if let newDuration {
                updatedEnd = updatedStart.addingTimeInterval(Double(newDuration) * 60)
            } else if rawDay != nil || rawTime != nil || newAllDay != live.isAllDay {
                updatedEnd = updatedStart.addingTimeInterval(existingDuration)
            }
            guard updatedEnd > updatedStart else {
                throw AssistantFailure(message: "The event end time must be after its start time.")
            }

            let updatedLocation: String
            if fields["newLocation"] is NSNull { updatedLocation = "" }
            else if let rawLoc = fields["newLocation"] as? String {
                guard rawLoc.count <= 300 else { throw AssistantFailure(message: "Use a shorter event location.") }
                updatedLocation = rawLoc.trimmingCharacters(in: .whitespacesAndNewlines)
            } else { updatedLocation = live.location }

            let updatedNotes: String
            if fields["newNotes"] is NSNull { updatedNotes = "" }
            else if let rawNotes = fields["newNotes"] as? String {
                guard rawNotes.count <= 2000 else { throw AssistantFailure(message: "Use shorter event notes.") }
                updatedNotes = rawNotes
            } else { updatedNotes = live.notes }

            var destCalID = live.calendarInfoID
            var destCalTitle = live.calendarTitle
            if let calQuery = (fields["newCalendar"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !calQuery.isEmpty {
                let writable = OccurrenceStore.shared.writableEventCalendars.map { (id: $0.id, title: $0.title) }
                guard let matched = AssistantCalendarQuery.resolveCalendar(named: calQuery, in: writable) else {
                    throw AssistantFailure(message: "Couldn’t find writable calendar “\(calQuery)”.")
                }
                destCalID = matched.id
                destCalTitle = matched.title
            }

            let added = try parseEmailAddresses(fields["addGuests"]) ?? []
            let removed = try parseEmailAddresses(fields["removeGuests"]) ?? []
            guard added.count + removed.count <= 25 else {
                throw AssistantFailure(message: "Update up to 25 guests at once.")
            }

            var recRule: String? = nil
            var recSummary: String? = nil
            if let rawRec = (fields["recurrence"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawRec.isEmpty {
                if rawRec == "none" {
                    recRule = "NONE"
                    recSummary = "Does not repeat"
                } else if let spec = try AssistantCalendarRecurrence.parse(fields, start: updatedStart, isAllDay: newAllDay, now: now, calendar: cal) {
                    recRule = spec.rrule
                    recSummary = spec.summary
                }
            }

            let scopeStr = ((fields["scope"] as? String) ?? "occurrence").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["occurrence", "this_and_following", "series"].contains(scopeStr) else {
                throw AssistantFailure(message: "Choose occurrence, this_and_following, or series.")
            }
            if scopeStr == "this_and_following", live.otherGuestCount + added.count + removed.count > 0 {
                throw AssistantFailure(message: "Splitting this and following events isn’t supported when an event has guests.")
            }

            let proposedTitle = newTitle ?? live.title
            let hasAnyChange = proposedTitle != live.title
                || updatedStart != live.start
                || updatedEnd != live.end
                || newAllDay != live.isAllDay
                || updatedLocation != live.location
                || updatedNotes != live.notes
                || destCalID != live.calendarInfoID
                || !added.isEmpty
                || !removed.isEmpty
                || recRule != nil
            guard hasAnyChange else {
                throw AssistantFailure(message: "No changes were specified for “\(live.title)”.")
            }

            action.title = proposedTitle
            action.day = AssistantLocalDay.key(updatedStart)
            action.start = updatedStart.ISO8601Format()
            action.end = updatedEnd.ISO8601Format()
            action.isAllDay = newAllDay
            action.location = updatedLocation
            action.notes = updatedNotes
            action.calendarID = destCalID
            action.calendarTitle = destCalTitle
            action.addedGuests = added.isEmpty ? nil : added
            action.removedGuests = removed.isEmpty ? nil : removed
            action.recurrenceRule = recRule
            action.recurrenceSummary = recSummary
            action.targetEventID = live.id
            action.targetCalendarID = live.calendarInfoID
            action.targetEtag = live.etag
            action.originalTitle = live.title
            action.originalStart = live.start.ISO8601Format()
            action.originalEnd = live.end.ISO8601Format()
            action.originalIsAllDay = live.isAllDay
            action.originalLocation = live.location
            action.originalCalendarTitle = live.calendarTitle
            action.originalNotes = live.notes
            action.isRecurring = live.isRecurring
            action.guestCount = live.otherGuestCount
            action.editScope = scopeStr
        case .eventCancel:
            let (_, live) = try await resolveLiveCalendarEvent(fields, now: now)
            let writable = OccurrenceStore.shared.writableEventCalendars
            guard writable.contains(where: { $0.id == live.calendarInfoID }) else {
                throw AssistantFailure(message: "“\(live.title)” is on a read-only calendar and cannot be cancelled.")
            }
            let scopeStr = ((fields["scope"] as? String) ?? "occurrence").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["occurrence", "this_and_following", "series"].contains(scopeStr) else {
                throw AssistantFailure(message: "Choose occurrence, this_and_following, or series.")
            }
            action.title = live.title
            action.day = AssistantLocalDay.key(live.start)
            action.start = live.start.ISO8601Format()
            action.end = live.end.ISO8601Format()
            action.isAllDay = live.isAllDay
            action.location = live.location
            action.calendarTitle = live.calendarTitle
            action.targetEventID = live.id
            action.targetCalendarID = live.calendarInfoID
            action.targetEtag = live.etag
            action.isRecurring = live.isRecurring
            action.guestCount = live.otherGuestCount
            action.editScope = scopeStr
        case .eventRsvp:
            let (_, live) = try await resolveLiveCalendarEvent(fields, now: now)
            guard let rawResponse = (fields["response"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let _ = GoogleCalendarRSVP(rawValue: rawResponse) else {
                throw AssistantFailure(message: "Choose accepted, declined, or tentative for your RSVP.")
            }
            guard let me = live.attendees.first(where: \.isCurrentUser) else {
                throw AssistantFailure(message: "You aren’t listed as a guest on “\(live.title)”, so there is no invitation to reply to.")
            }
            action.title = live.title
            action.day = AssistantLocalDay.key(live.start)
            action.start = live.start.ISO8601Format()
            action.end = live.end.ISO8601Format()
            action.isAllDay = live.isAllDay
            action.calendarTitle = live.calendarTitle
            action.targetEventID = live.id
            action.targetCalendarID = live.calendarInfoID
            action.rsvpResponse = rawResponse
            action.originalRsvp = me.responseStatus
        case .mailDraft:
            #if !BANANA_PUBLIC
            let (source, scope, fingerprint) = try await readyMailSession()
            let modeStr = ((fields["mode"] as? String) ?? "new").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if modeStr == "new" {
                let req = try AssistantMailQuery.MailDraftRequest.parse(fields)
                let chosenAccount = req.account ?? source.accounts.first(where: { $0.state == .connected && source.permitsChanges(to: .scope(MailScope(place: .mailbox(.drafts), account: $0.id), from: nil)) })?.id
                guard let account = chosenAccount ?? source.accounts.first(where: { $0.state == .connected })?.id else {
                    throw AssistantFailure(message: "Connect an Email account before drafting an email.")
                }
                guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
                    throw AssistantFailure(message: "Email access changed. Try again.")
                }
                action.title = req.subject
                action.mailDraftMode = "new"
                action.mailAccount = account
                action.mailTo = req.to
                action.mailCc = req.cc.isEmpty ? nil : req.cc
                action.mailBcc = req.bcc.isEmpty ? nil : req.bcc
                action.mailSubject = req.subject
                action.mailBody = req.body
                action.mailAccessFingerprint = fingerprint
            } else {
                let req = try AssistantMailQuery.MailReplyRequest.parse(fields)
                let preview = try await source.assistantPrepareReplyPreview(
                    selectionKey: req.selectionKey,
                    query: req.query,
                    sender: req.sender,
                    mode: req.mode,
                    overrideTo: req.to,
                    overrideCc: req.cc
                )
                guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
                    throw AssistantFailure(message: "Email access changed. Try again.")
                }
                action.title = preview.subject
                action.mailDraftMode = req.mode.rawValue
                action.mailAccount = preview.account
                action.mailConversationID = preview.conversationID.text
                action.mailMessageID = preview.messageID.message
                action.mailTo = preview.to
                action.mailCc = preview.cc.isEmpty ? nil : preview.cc
                action.mailSubject = preview.subject
                action.mailBody = req.body
                action.mailAccessFingerprint = fingerprint
            }
            #else
            throw AssistantFailure(message: "Email isn’t available in this build.")
            #endif
        case .mailTriage:
            #if !BANANA_PUBLIC
            let (source, scope, fingerprint) = try await readyMailSession()
            let req = try AssistantMailQuery.MailTriageRequest.parse(fields, now: now, calendar: AssistantLocalDay.calendar())
            let targets = try await source.assistantResolveTriageTargets(
                selectionKeys: req.selectionKeys,
                query: req.query,
                sender: req.sender,
                mailbox: req.mailbox
            )
            guard !targets.isEmpty else {
                throw AssistantFailure(message: "I couldn’t find any matching email threads on this device.")
            }
            guard source.permitsChanges(to: .conversations(targets.map(\.conversationID))) else {
                throw AssistantFailure(message: "Modifying email isn’t permitted on this account.")
            }
            var resolvedLabel: MailLabelRef? = nil
            if let labelName = req.label, (req.action == .addLabel || req.action == .removeLabel) {
                let accounts = Set(targets.map(\.conversationID.account))
                guard accounts.count == 1, let onlyAccount = accounts.first else {
                    throw AssistantFailure(message: "Apply or remove labels on emails from one account at a time.")
                }
                resolvedLabel = try await source.assistantResolveLabel(named: labelName, account: onlyAccount)
            }
            var unsubscribeURL: String? = nil
            if req.action == .unsubscribe {
                guard targets.count == 1, let url = targets[0].oneClickUnsubscribeURL else {
                    throw AssistantFailure(message: "This email doesn’t offer one-click unsubscribe here. Open Email to unsubscribe.")
                }
                unsubscribeURL = url.absoluteString
            }
            guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
                throw AssistantFailure(message: "Email access changed. Try again.")
            }
            action.mailTriageAction = req.action.rawValue
            action.mailTriageLabel = resolvedLabel?.name ?? req.label
            action.mailTriageLabelID = resolvedLabel?.id
            action.mailSnoozeUntil = req.snoozeUntil?.ISO8601Format()
            action.mailUnsubscribeURL = unsubscribeURL
            action.mailTargets = targets.map {
                AssistantAction.MailTargetSummary(
                    id: $0.selectionKey,
                    conversationID: $0.conversationID.text,
                    subject: $0.subject,
                    sender: $0.sender,
                    date: $0.date.formatted(date: .abbreviated, time: .shortened),
                    account: $0.conversationID.account
                )
            }
            action.mailAccessFingerprint = fingerprint
            action.title = Self.triageTitle(action: req.action, count: targets.count, label: action.mailTriageLabel, snoozeUntil: req.snoozeUntil)
            #else
            throw AssistantFailure(message: "Email isn’t available in this build.")
            #endif
        case .whatsAppDraft:
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            guard FeatureAccessStore.shared.whatsAppAvailable else {
                throw AssistantFailure(message: "WhatsApp is unavailable for this account.")
            }
            let body = ((fields["body"] as? String) ?? (fields["message"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, body.count <= 4000 else {
                throw AssistantFailure(message: "Write a message between 1 and 4,000 characters.")
            }
            let requestedJID = (fields["chatJID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let requestedChat = ((fields["chat"] as? String) ?? (fields["to"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let allChats = await AssistantCapabilities.loadWhatsAppChatRecords(query: requestedChat, includeArchived: true, limit: 50)
            let resolved: (jid: String, title: String, isGroup: Bool)
            if let requestedJID, !requestedJID.isEmpty {
                if let match = allChats.first(where: { $0.jid == requestedJID }) {
                    resolved = (match.jid, match.title, match.isGroup)
                } else {
                    let fallbackTitle = requestedChat?.isEmpty == false ? requestedChat! : Self.readableWhatsAppTitle(for: requestedJID)
                    resolved = (requestedJID, fallbackTitle, requestedJID.hasSuffix("@g.us"))
                }
            } else if let requestedChat, !requestedChat.isEmpty {
                let exact = allChats.filter { $0.title.caseInsensitiveCompare(requestedChat) == .orderedSame }
                let matches = exact.isEmpty
                    ? allChats.filter { $0.title.localizedCaseInsensitiveContains(requestedChat) || $0.jid.localizedCaseInsensitiveContains(requestedChat) }
                    : exact
                if matches.count == 1 {
                    resolved = (matches[0].jid, matches[0].title, matches[0].isGroup)
                } else if matches.count > 1 {
                    let names = matches.prefix(4).map(\.title).joined(separator: ", ")
                    throw AssistantFailure(message: "Multiple WhatsApp chats match “\(requestedChat)” (\(names)). Specify which chat.")
                } else {
                    let digits = requestedChat.filter(\.isNumber)
                    guard digits.count >= 7, digits.count <= 15 else {
                        throw AssistantFailure(message: "Couldn’t find a WhatsApp chat for “\(requestedChat)”.")
                    }
                    resolved = ("\(digits)@s.whatsapp.net", requestedChat, false)
                }
            } else {
                throw AssistantFailure(message: "Specify who to message on WhatsApp.")
            }
            action.whatsAppJID = resolved.jid
            action.whatsAppChatTitle = resolved.title
            action.whatsAppIsGroup = resolved.isGroup
            action.whatsAppBody = body
            action.title = "Message \(resolved.title)"
            #else
            throw AssistantFailure(message: "WhatsApp isn’t available in this build.")
            #endif
        case .whatsAppTriage:
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            guard FeatureAccessStore.shared.whatsAppAvailable else {
                throw AssistantFailure(message: "WhatsApp is unavailable for this account.")
            }
            guard let rawAction = (fields["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let parsed = AssistantDailyQuery.WhatsApp.TriageAction(rawValue: rawAction) else {
                throw AssistantFailure(message: "Choose archive, unarchive, mark_read, or mark_unread.")
            }
            let rawJIDs = (fields["chatJIDs"] as? [String]) ?? (fields["chatJID"] as? String).map { [$0] } ?? []
            let chatQuery = ((fields["chat"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let allChats = await AssistantCapabilities.loadWhatsAppChatRecords(query: chatQuery, includeArchived: true, limit: 50)
            var targets: [AssistantAction.WhatsAppTargetSummary] = []
            if !rawJIDs.isEmpty {
                for jid in rawJIDs.prefix(10) {
                    if let chat = allChats.first(where: { $0.jid == jid }) {
                        targets.append(.init(id: chat.jid, jid: chat.jid, title: chat.title, isGroup: chat.isGroup))
                    } else {
                        targets.append(.init(id: jid, jid: jid, title: Self.readableWhatsAppTitle(for: jid), isGroup: jid.hasSuffix("@g.us")))
                    }
                }
            } else if let chatQuery, !chatQuery.isEmpty {
                let matches = allChats.filter { $0.title.localizedCaseInsensitiveContains(chatQuery) }
                targets = matches.prefix(10).map { .init(id: $0.jid, jid: $0.jid, title: $0.title, isGroup: $0.isGroup) }
            }
            guard !targets.isEmpty else {
                throw AssistantFailure(message: "Couldn’t find any matching WhatsApp chats.")
            }
            action.whatsAppTriageAction = parsed.rawValue
            action.whatsAppTargets = targets
            let noun = targets.count == 1 ? targets[0].title : "\(targets.count) WhatsApp chats"
            switch parsed {
            case .archive: action.title = "Archive \(noun)"
            case .unarchive: action.title = "Unarchive \(noun)"
            case .markRead: action.title = "Mark \(noun) read"
            case .markUnread: action.title = "Mark \(noun) unread"
            }
            #else
            throw AssistantFailure(message: "WhatsApp isn’t available in this build.")
            #endif
        case .note:
            let text = (action.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 4000 else { throw AssistantFailure(message: "A note needs between 1 and 4,000 characters.") }
            action.notes = text
            action.title = "New note"
        case .noteUpdate:
            #if BANANA_MODULE_NOTES
            let noteAction = ((fields["action"] as? String) ?? "append").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["append", "replace", "archive", "unarchive"].contains(noteAction) else {
                throw AssistantFailure(message: "Choose append, replace, archive, or unarchive for a note.")
            }
            let noteIDRaw = (fields["noteId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let noteQuery = ((fields["noteTitle"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedNote: VoiceNote
            if let noteIDRaw, let uuid = UUID(uuidString: noteIDRaw), let found = VoiceNoteStore.shared.note(uuid) {
                matchedNote = found
            } else if let noteQuery, !noteQuery.isEmpty {
                let hits = await VoiceNoteStore.shared.searchResults(noteQuery, limit: 6)
                let exact = hits.filter { $0.displayTitle.caseInsensitiveCompare(noteQuery) == .orderedSame }
                if exact.count == 1 {
                    matchedNote = exact[0]
                } else if hits.count == 1 {
                    matchedNote = hits[0]
                } else if hits.count > 1 {
                    let choices = hits.prefix(4).map(\.displayTitle).joined(separator: "; ")
                    throw AssistantFailure(message: "Multiple notes match “\(noteQuery)”: \(choices). Specify which note.")
                } else {
                    throw AssistantFailure(message: "Couldn’t find a note matching “\(noteQuery)”.")
                }
            } else {
                throw AssistantFailure(message: "Specify which note to update.")
            }
            action.targetNoteID = matchedNote.id.uuidString
            action.noteAction = noteAction
            action.originalTitle = matchedNote.displayTitle
            if noteAction == "append" || noteAction == "replace" {
                let text = ((fields["text"] as? String) ?? (action.notes ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 4000 else {
                    throw AssistantFailure(message: "Provide note text between 1 and 4,000 characters.")
                }
                action.notes = text
                action.title = noteAction == "append" ? "Add to “\(matchedNote.displayTitle)”" : "Update “\(matchedNote.displayTitle)”"
            } else {
                action.notes = matchedNote.transcript
                action.title = noteAction == "archive" ? "Archive “\(matchedNote.displayTitle)”" : "Unarchive “\(matchedNote.displayTitle)”"
            }
            #else
            throw AssistantFailure(message: "Notes are not enabled in this build.")
            #endif
        case .taskUpdate:
            let taskAction = ((fields["action"] as? String) ?? "complete").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["complete", "reopen", "update", "delete"].contains(taskAction) else {
                throw AssistantFailure(message: "Choose complete, reopen, update, or delete for a reminder.")
            }
            await OccurrenceStore.shared.recomputeIfStale(reason: "assistant task update lookup")
            let rawID = (fields["taskId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = ((fields["taskTitle"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let tasks = OccurrenceStore.shared.occurrences.filter { $0.behavior == .task && $0.reminderID != nil }
            let matched: Occurrence
            if let rawID, !rawID.isEmpty,
               let exact = tasks.first(where: { $0.id == rawID || $0.reminderID == rawID }) {
                matched = exact
            } else if let rawTitle, !rawTitle.isEmpty {
                let exactTitle = tasks.filter { $0.title.caseInsensitiveCompare(rawTitle) == .orderedSame }
                let partial = exactTitle.isEmpty
                    ? tasks.filter { $0.title.localizedCaseInsensitiveContains(rawTitle) }
                    : exactTitle
                let prioritized = taskAction == "complete" ? (partial.filter { !$0.completed }.isEmpty ? partial : partial.filter { !$0.completed }) : partial
                if prioritized.count == 1 {
                    matched = prioritized[0]
                } else if prioritized.count > 1 {
                    let choices = prioritized.prefix(4).map { occ in
                        "\(occ.title) (\(occ.start.formatted(date: .abbreviated, time: .omitted)))"
                    }.joined(separator: "; ")
                    throw AssistantFailure(message: "Multiple reminders match “\(rawTitle)”: \(choices). Specify which one.")
                } else {
                    throw AssistantFailure(message: "Couldn’t find a reminder matching “\(rawTitle)”.")
                }
            } else {
                throw AssistantFailure(message: "Specify which reminder to update.")
            }
            guard let reminderID = matched.reminderID else {
                throw AssistantFailure(message: "That reminder cannot be modified here.")
            }
            action.targetTaskID = reminderID
            action.taskAction = taskAction
            action.originalTitle = matched.title
            action.originalStart = matched.start.ISO8601Format()
            let newTitle = (fields["newTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            action.title = (newTitle?.isEmpty == false ? newTitle! : matched.title)
            if let newNotes = fields["newNotes"] as? String { action.notes = newNotes }
            if let newPriority = fields["newPriority"] as? Int, [0, 1, 5, 9].contains(newPriority) {
                action.priority = newPriority
            }
            let rawNewDay = (fields["newDay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawNewTime = (fields["newTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawNewDay, !rawNewDay.isEmpty {
                let key = try day(["day": rawNewDay], now: now)
                let base = try AssistantLocalDay.date(key)
                if let rawNewTime, !rawNewTime.isEmpty {
                    let due = try parseLocalTime(rawNewTime, on: base)
                    action.day = key; action.start = due.ISO8601Format(); action.hasTime = true
                } else {
                    action.day = key; action.start = base.ISO8601Format(); action.hasTime = false
                }
            } else if let rawNewTime, !rawNewTime.isEmpty {
                let base = AssistantLocalDay.calendar().startOfDay(for: matched.start)
                let due = try parseLocalTime(rawNewTime, on: base)
                action.day = AssistantLocalDay.key(due); action.start = due.ISO8601Format(); action.hasTime = true
            }
        case .alarm:
            let alarmAction = ((fields["action"] as? String) ?? "create").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["create", "cancel"].contains(alarmAction) else {
                throw AssistantFailure(message: "Choose create or cancel for an alarm.")
            }
            action.alarmAction = alarmAction
            if alarmAction == "create" {
                let label = ((fields["label"] as? String) ?? action.title).trimmingCharacters(in: .whitespacesAndNewlines)
                let fire: Date
                if let minutes = fields["inMinutes"] as? Int, (1...1440).contains(minutes) {
                    fire = now.addingTimeInterval(Double(minutes * 60))
                } else if let time = fields["time"] as? String {
                    let dayKey = try day(fields, now: now)
                    let base = try AssistantLocalDay.date(dayKey)
                    var candidate = try parseLocalTime(time, on: base)
                    if fields["day"] == nil && fields["relativeDay"] == nil && candidate <= now {
                        candidate = AssistantLocalDay.calendar().date(byAdding: .day, value: 1, to: candidate) ?? candidate.addingTimeInterval(86_400)
                    }
                    fire = candidate
                } else {
                    throw AssistantFailure(message: "Specify what time the alarm should ring or how many minutes from now.")
                }
                guard fire > now else {
                    throw AssistantFailure(message: "Choose a future time for the alarm.")
                }
                action.title = label
                action.start = fire.ISO8601Format()
                action.day = AssistantLocalDay.key(fire)
            } else {
                guard let alarmStore = OccurrenceStore.shared.alarms else {
                    throw AssistantFailure(message: "Alarms aren’t available right now.")
                }
                alarmStore.pruneExpiredOneOffs()
                let rawID = (fields["alarmId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let labelQuery = ((fields["label"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
                let matched: OneOffAlarm?
                if let rawID, let uuid = UUID(uuidString: rawID) {
                    matched = alarmStore.oneOffAlarms.first(where: { $0.id == uuid })
                } else if let labelQuery, !labelQuery.isEmpty {
                    let hits = alarmStore.oneOffAlarms.filter { $0.title.localizedCaseInsensitiveContains(labelQuery) }
                    if hits.count > 1 {
                        let choices = hits.prefix(4).map { "\($0.title) (\($0.fire.formatted(date: .omitted, time: .shortened)))" }.joined(separator: "; ")
                        throw AssistantFailure(message: "Multiple alarms match “\(labelQuery)”: \(choices). Specify which alarm.")
                    }
                    matched = hits.first
                } else if alarmStore.oneOffAlarms.count == 1 {
                    matched = alarmStore.oneOffAlarms.first
                } else if alarmStore.oneOffAlarms.count > 1 {
                    let choices = alarmStore.oneOffAlarms.prefix(4).map { "\($0.title) (\($0.fire.formatted(date: .omitted, time: .shortened)))" }.joined(separator: "; ")
                    throw AssistantFailure(message: "You have multiple alarms set: \(choices). Specify which one to cancel.")
                } else {
                    matched = nil
                }
                guard let target = matched else {
                    throw AssistantFailure(message: "Couldn’t find that alarm.")
                }
                action.targetAlarmID = target.id.uuidString
                action.title = target.title
                action.start = target.fire.ISO8601Format()
                action.day = AssistantLocalDay.key(target.fire)
            }
        case .routineAction:
            let op = ((fields["action"] as? String) ?? "complete_today").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["complete_today", "skip_today", "enable", "disable"].contains(op) else {
                throw AssistantFailure(message: "Choose complete_today, skip_today, enable, or disable for a routine.")
            }
            let rawID = (fields["routineId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameQuery = ((fields["name"] as? String) ?? (fields["query"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let routines = RoutineStore.shared.routines
            let matched: Routine?
            if let rawID, let uuid = UUID(uuidString: rawID) {
                matched = routines.first(where: { $0.id == uuid })
            } else if let nameQuery, !nameQuery.isEmpty {
                let exact = routines.filter { $0.name.caseInsensitiveCompare(nameQuery) == .orderedSame }
                let hits = exact.isEmpty ? routines.filter { $0.name.localizedCaseInsensitiveContains(nameQuery) } : exact
                if hits.count > 1 {
                    let choices = hits.prefix(4).map(\.name).joined(separator: "; ")
                    throw AssistantFailure(message: "Multiple routines match “\(nameQuery)”: \(choices). Specify which one.")
                }
                matched = hits.first
            } else {
                matched = nil
            }
            guard let routine = matched else {
                throw AssistantFailure(message: "Couldn’t find a matching routine.")
            }
            action.targetRoutineID = routine.id.uuidString
            action.routineAction = op
            action.title = routine.name
            action.day = AssistantLocalDay.key(now)
        case .takenLog:
            #if BANANA_MODULE_FOOD
            guard FeatureAccessStore.fitnessAllowed else {
                throw AssistantFailure(message: "Taken is unavailable for this account.")
            }
            await WellnessStore.shared.whenLoaded()
            let statusStr = ((fields["status"] as? String) ?? "taken").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["taken", "skipped"].contains(statusStr) else {
                throw AssistantFailure(message: "Choose taken or skipped.")
            }
            let dayKey = try day(fields, now: now)
            let targetDay = try AssistantLocalDay.date(dayKey)
            let enabled = WellnessStore.shared.supplements.filter(\.enabled)
            let requestedIDs = (fields["ids"] as? [String]) ?? []
            let requestedNames = (fields["names"] as? [String]) ?? (fields["name"] as? String).map { [$0] } ?? []
            let allDue = fields["allDue"] as? Bool ?? false
            var matched: [SupplementSchedule] = []
            if allDue {
                let cal = AssistantLocalDay.calendar()
                let unlogged = enabled.filter { WellnessStore.shared.supplementStatus($0.id, on: targetDay, calendar: cal) == nil }
                if cal.isDate(targetDay, inSameDayAs: now) {
                    let horizon = now.addingTimeInterval(3600)
                    let dueNow = unlogged.filter { sup in
                        guard let scheduled = cal.date(bySettingHour: sup.safeHour, minute: sup.safeMinute, second: 0, of: targetDay) else { return true }
                        return scheduled <= horizon
                    }
                    matched = dueNow.isEmpty ? unlogged : dueNow
                } else {
                    matched = unlogged
                }
            } else if !requestedIDs.isEmpty {
                let uuids = Set(requestedIDs.compactMap(UUID.init(uuidString:)))
                matched = enabled.filter { uuids.contains($0.id) }
            } else if !requestedNames.isEmpty {
                var seen = Set<UUID>()
                for name in requestedNames {
                    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { continue }
                    if let hit = enabled.first(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame })
                        ?? enabled.first(where: { $0.name.localizedCaseInsensitiveContains(clean) }),
                       seen.insert(hit.id).inserted {
                        matched.append(hit)
                    }
                }
            }
            guard !matched.isEmpty else {
                throw AssistantFailure(message: allDue ? "All scheduled supplements and medications are already logged for that day." : "Couldn’t find those supplements or medications in Taken.")
            }
            action.takenStatus = statusStr
            action.day = dayKey
            action.takenItems = matched.prefix(12).map {
                AssistantAction.TakenTargetSummary(id: $0.id.uuidString, name: $0.name, dose: $0.dose, kind: $0.kind.rawValue)
            }
            let label = matched.count == 1 ? matched[0].name : "\(matched.count) items"
            action.title = statusStr == "taken" ? "Log \(label) as taken" : "Skip \(label)"
            #else
            throw AssistantFailure(message: "Taken is not enabled in this build.")
            #endif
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
            if section.requiresBodyAccess && !FeatureAccessStore.fitnessAllowed {
                throw AssistantFailure(message: "Body is unavailable for this account.")
            }
            if section == .mail, !ModuleStore.shared.includes(.email) {
                throw AssistantFailure(message: "Email is unavailable in this build or is turned off.")
            }
            action.title = section.title
        case .search:
            let query = (action.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 120 else { throw AssistantFailure(message: "Enter a short search phrase.") }
            action.query = query; action.title = "Results for “\(query)”"
            let scope = try AssistantSearchScope(action.section)
            if scope == .plan {
                let found = await calendarSearch(query)
                action.results = found.results
                action.hasMoreResults = found.hasMore ? true : nil
            } else {
                let found = await search(query, scope: scope)
                action.results = found.results
                action.hasMoreResults = found.hasMore ? true : nil
            }
        }
        return action
    }

    private static func readableWhatsAppTitle(for jid: String) -> String {
        if jid.hasSuffix("@s.whatsapp.net") {
            let digits = String(jid.dropLast("@s.whatsapp.net".count))
            if digits.allSatisfy(\.isNumber), !digits.isEmpty {
                return "+\(digits)"
            }
        }
        if jid.hasSuffix("@g.us") { return "WhatsApp group" }
        return jid
    }

    private static func day(_ fields: [String: Any], now: Date) throws -> String {
        let requested = fields["day"] as? String ?? fields["relativeDay"] as? String ?? "today"
        switch requested {
        case "today": return AssistantLocalDay.key(now)
        case "tomorrow": return AssistantLocalDay.key(AssistantLocalDay.calendar().date(byAdding: .day, value: 1, to: now)!)
        case "yesterday": return AssistantLocalDay.key(AssistantLocalDay.calendar().date(byAdding: .day, value: -1, to: now)!)
        default:
            let key = AssistantLocalDay.key(requested, now: now, calendar: AssistantLocalDay.calendar())
            _ = try AssistantLocalDay.date(key)
            return key
        }
    }

    private static func parseLocalTime(_ time: String, on baseDay: Date) throws -> Date {
        let pieces = time.split(separator: ":", omittingEmptySubsequences: false)
        let cal = AssistantLocalDay.calendar()
        guard pieces.count == 2, pieces[0].count == 2, pieces[1].count == 2,
              let hour = Int(pieces[0]), let minute = Int(pieces[1]), (0...23).contains(hour), (0...59).contains(minute),
              let date = cal.date(bySettingHour: hour, minute: minute, second: 0, of: baseDay),
              cal.component(.hour, from: date) == hour,
              cal.component(.minute, from: date) == minute else {
            throw AssistantFailure(message: "Use a valid local time in 24-hour HH:mm format.")
        }
        return date
    }

    private static func parseEmailAddresses(_ raw: Any?) throws -> [String]? {
        guard let raw, !(raw is NSNull) else { return nil }
        let rawList: [String]
        if let arr = raw as? [Any] {
            var collected: [String] = []
            for item in arr {
                guard let str = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else {
                    throw AssistantFailure(message: "Each guest must be a valid email address.")
                }
                collected.append(str.lowercased())
            }
            rawList = collected
        } else if let str = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            rawList = [str.lowercased()]
        } else {
            return []
        }
        var seen = Set<String>()
        var result: [String] = []
        for email in rawList {
            guard AssistantContactQuery.isPlausibleEmail(email) else {
                throw AssistantFailure(message: "Look up contacts first or provide valid email addresses for each guest.")
            }
            if seen.insert(email).inserted { result.append(email) }
        }
        return result
    }

    private static func resolveLiveCalendarEvent(
        _ fields: [String: Any],
        now: Date
    ) async throws -> (record: AssistantCalendarQuery.EventRecord, event: GoogleCalendarEvent) {
        let cal = Calendar.app
        let store = OccurrenceStore.shared
        let google = GoogleCalendarService.shared
        let settings = SmartScheduleStore.shared.settings
        let eventKey = (fields["eventKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let eventTitle = (fields["eventTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let eventDay = (fields["eventDay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let windowStart: Date
        let windowEnd: Date
        if let eventDay, !eventDay.isEmpty {
            let dayKey = AssistantLocalDay.key(eventDay, now: now, calendar: cal)
            let day = try AssistantCalendarQuery.parseDay(dayKey, calendar: cal)
            windowStart = day
            windowEnd = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        } else {
            let today = cal.startOfDay(for: now)
            windowStart = cal.date(byAdding: .day, value: -14, to: today) ?? today
            windowEnd = cal.date(byAdding: .day, value: max(store.horizonDays, 90), to: today) ?? today.addingTimeInterval(90 * 86_400)
        }

        await store.recomputeIfStale(reason: "assistant target event lookup")
        var calendarTitles: [String: String] = [:]
        for item in SmartScheduleStore.shared.availableCalendars { calendarTitles[item.id] = item.title }
        for item in google.calendars {
            let infoID = GoogleCalendarService.calendarInfoID(item.id)
            calendarTitles[infoID] = calendarTitles[infoID] ?? item.displayTitle
        }

        var records: [AssistantCalendarQuery.EventRecord] = []
        let localItems = store.planningWindow(from: windowStart, to: windowEnd)
        for occ in localItems where (occ.behavior == .event || occ.behavior == .allDay) && occ.meeting?.isAvailabilityOnly != true {
            let meeting = occ.meeting
            records.append(AssistantCalendarQuery.EventRecord(
                id: meeting?.eventID ?? occ.id,
                title: occ.title,
                start: occ.start,
                end: occ.end ?? occ.resolvedEnd,
                isAllDay: occ.behavior == .allDay || meeting?.isAllDay == true,
                calendarTitle: meeting?.calendarID.flatMap { calendarTitles[$0] },
                location: meeting?.address,
                details: meeting?.searchDetails,
                isRecurring: meeting?.isRecurring ?? false
            ))
        }
        if google.isConnected {
            let fetch = await google.windowFetch(from: windowStart, to: windowEnd, excluding: settings.excludedCalendarIDs, allDay: settings.allDayChoice)
            for meeting in fetch.window.meetings + fetch.window.allDayEvents where !meeting.isAvailabilityOnly {
                records.append(AssistantCalendarQuery.EventRecord(
                    id: meeting.eventID,
                    title: meeting.title,
                    start: meeting.start,
                    end: meeting.end,
                    isAllDay: meeting.isAllDay,
                    calendarTitle: meeting.calendarID.flatMap { calendarTitles[$0] },
                    location: meeting.address,
                    details: meeting.searchDetails,
                    isRecurring: meeting.isRecurring
                ))
            }
        }

        let match = AssistantCalendarQuery.resolveEventTarget(
            eventKey: eventKey,
            eventTitle: eventTitle,
            eventDay: eventDay,
            in: records,
            now: now,
            calendar: cal
        )
        switch match {
        case .notFound:
            throw AssistantFailure(message: "I couldn’t find that event on your calendar.")
        case .ambiguous(let candidates):
            let choices = candidates.prefix(4).map { item in
                let d = AssistantCalendarQuery.dayKey(item.start, calendar: cal)
                let t = item.isAllDay ? "All-day" : item.start.formatted(date: .omitted, time: .shortened)
                return "\(item.title) on \(d) (\(t))"
            }.joined(separator: "; ")
            throw AssistantFailure(message: "Multiple matching events were found: \(choices). Specify the date or event.")
        case .unique(let record):
            guard let infoID = record.id, !infoID.isEmpty else {
                throw AssistantFailure(message: "That event isn’t linked to a writable Google Calendar entry.")
            }
            let live = try await google.event(infoID: infoID)
            return (record, live)
        }
    }

    static func hasExternalEventConflict(action: AssistantAction, live: GoogleCalendarEvent) -> Bool {
        guard let expectedEtag = action.targetEtag,
              let currentEtag = live.etag,
              expectedEtag != currentEtag else {
            return false
        }
        if let origTitle = action.originalTitle, origTitle != live.title { return true }
        if let origStart = action.originalStart.flatMap({ try? Date($0, strategy: .iso8601) }),
           abs(origStart.timeIntervalSince(live.start)) >= 1 {
            return true
        }
        if let origEnd = action.originalEnd.flatMap({ try? Date($0, strategy: .iso8601) }),
           abs(origEnd.timeIntervalSince(live.end)) >= 1 {
            return true
        }
        if let origAllDay = action.originalIsAllDay, origAllDay != live.isAllDay { return true }
        if let origLocation = action.originalLocation, origLocation != live.location { return true }
        if let origNotes = action.originalNotes, origNotes != live.notes { return true }
        return false
    }

    static func executeEventUpdate(_ action: AssistantAction, scope: GoogleCalendarEventScope) async throws {
        guard action.kind == .eventUpdate,
              let targetID = action.targetEventID,
              let proposedStart = action.start.flatMap({ try? Date($0, strategy: .iso8601) }),
              let proposedEnd = action.end.flatMap({ try? Date($0, strategy: .iso8601) }) else {
            throw AssistantFailure(message: "This event update draft is missing event details.")
        }
        let google = GoogleCalendarService.shared
        let source = try await google.event(infoID: targetID)
        if hasExternalEventConflict(action: action, live: source) {
            throw AssistantFailure(message: "This event changed in Google Calendar since you opened it. Open it again to see the change, then make yours.")
        }
        var edited = source
        edited.title = action.title
        edited.start = proposedStart
        edited.end = proposedEnd
        edited.isAllDay = action.isAllDay ?? source.isAllDay
        if let loc = action.location { edited.location = loc }
        if let notes = action.notes { edited.notes = notes }

        let recurrenceChange: GoogleRecurrenceChange
        if let rule = action.recurrenceRule {
            recurrenceChange = rule == "NONE"
                ? (source.isRecurring ? .endAfterOccurrence : .unchanged)
                : .setRule(rule)
        } else {
            recurrenceChange = .unchanged
        }

        let guestChange = GoogleGuestChange(adding: action.addedGuests ?? [], removing: action.removedGuests ?? [])
        let destCalID = action.calendarID ?? source.calendarInfoID
        let fieldsChanged = edited.patchFields != source.patchFields || destCalID != source.calendarInfoID
        let message = "Updated \u{201C}\(edited.title)\u{201D}" + GoogleGuestChange.savedSuffix(
            invited: action.addedGuests ?? [],
            removed: action.removedGuests ?? []
        )
        try SmartScheduleStore.shared.saveEventEdit(.init(
            original: source,
            edited: edited,
            destinationCalendarID: source.canEdit ? destCalID : source.calendarInfoID,
            scope: recurrenceChange != .unchanged ? .series : scope,
            recurrence: recurrenceChange,
            fieldsChanged: fieldsChanged,
            guests: guestChange,
            message: message
        ))
    }

    static func executeEventCancel(_ action: AssistantAction, scope: GoogleCalendarEventScope) async throws {
        guard action.kind == .eventCancel, let targetID = action.targetEventID else {
            throw AssistantFailure(message: "This cancellation draft is missing the event identifier.")
        }
        try await GoogleCalendarService.shared.deleteEvent(eventInfoID: targetID, scope: scope)
        await SmartScheduleStore.shared.refreshAgenda()
        await OccurrenceStore.shared.recompute(reason: "calendar event cancelled")
    }

    static func executeEventRSVP(_ action: AssistantAction, response: GoogleCalendarRSVP) async throws {
        guard action.kind == .eventRsvp,
              let targetID = action.targetEventID,
              let route = GoogleCalendarIDs.rawEventRoute(from: targetID) else {
            throw AssistantFailure(message: "This RSVP draft is missing the event identifier.")
        }
        try await GoogleCalendarService.shared.respondToInvite(calendarID: route.calendarID, eventID: route.eventID, with: response)
        await SmartScheduleStore.shared.refreshAgenda()
        await OccurrenceStore.shared.recompute(reason: "calendar invite RSVP")
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    static func sendWhatsAppMessage(_ action: AssistantAction, body: String) async throws {
        guard action.kind == .whatsAppDraft,
              let jid = action.whatsAppJID, !jid.isEmpty else {
            throw AssistantFailure(message: "This WhatsApp draft is missing the recipient.")
        }
        let clean = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw AssistantFailure(message: "Write a message before sending.")
        }
        #if os(macOS)
        let wa = MacWhatsAppAccount.shared
        guard FeatureAccessStore.shared.whatsAppAvailable, let account = wa.accountID else {
            throw AssistantFailure(message: "WhatsApp is not linked on this Mac.")
        }
        _ = try await wa.sendNewMessage(clean, to: jid, account: account)
        #elseif os(iOS)
        guard MobileWhatsApp.shared.isLinked else {
            throw AssistantFailure(message: "WhatsApp is not linked on this device.")
        }
        _ = try await MobileWhatsApp.shared.send(clean, in: jid)
        #else
        throw AssistantFailure(message: "WhatsApp is unavailable on this platform.")
        #endif
    }

    static func executeWhatsAppTriage(_ action: AssistantAction) async throws {
        guard action.kind == .whatsAppTriage,
              let raw = action.whatsAppTriageAction,
              let parsed = AssistantDailyQuery.WhatsApp.TriageAction(rawValue: raw),
              let targets = action.whatsAppTargets, !targets.isEmpty else {
            throw AssistantFailure(message: "Invalid WhatsApp action.")
        }
        #if os(macOS)
        let wa = MacWhatsAppAccount.shared
        for target in targets {
            switch parsed {
            case .archive: try await wa.setArchived(true, chatJID: target.jid)
            case .unarchive: try await wa.setArchived(false, chatJID: target.jid)
            case .markRead: try await wa.setRead(true, chatJID: target.jid)
            case .markUnread: try await wa.setRead(false, chatJID: target.jid)
            }
        }
        #elseif os(iOS)
        let wa = MobileWhatsApp.shared
        guard let owner = wa.ownerAccount else {
            throw AssistantFailure(message: "WhatsApp is not linked on this device.")
        }
        for target in targets {
            switch parsed {
            case .archive: try await wa.changeChat(target.jid, action: "archive")
            case .unarchive: try await wa.changeChat(target.jid, action: "unarchive")
            case .markRead: _ = try wa.read(target.jid, through: nil, owner: owner, read: true)
            case .markUnread: _ = try wa.read(target.jid, through: nil, owner: owner, read: false)
            }
        }
        #else
        throw AssistantFailure(message: "WhatsApp is unavailable on this platform.")
        #endif
    }
    #endif

    static func executeTaskUpdate(_ action: AssistantAction) async throws {
        guard action.kind == .taskUpdate,
              let reminderID = action.targetTaskID,
              let op = action.taskAction else {
            throw AssistantFailure(message: "This reminder action is missing details.")
        }
        let store = OccurrenceStore.shared
        switch op {
        case "complete":
            if let error = store.completeTaskNow(reminderID: reminderID) {
                throw AssistantFailure(message: error)
            }
        case "reopen":
            store.completeTask(reminderID: reminderID, completed: false)
            await store.recompute(reason: "assistant reopen task")
        case "delete":
            try await store.deleteTask(reminderID: reminderID)
        case "update":
            guard let existing = store.editableTask(reminderID) else {
                throw AssistantFailure(message: "Couldn’t load that reminder to edit it.")
            }
            let due = action.start.flatMap({ try? Date($0, strategy: .iso8601) }) ?? existing.due
            let hasTime = action.hasTime ?? existing.hasTime
            try await store.updateTask(
                reminderID: reminderID,
                title: action.title.isEmpty ? existing.title : action.title,
                due: due,
                hasTime: hasTime,
                durationMinutes: TaskDurationStore.shared.minutes(for: reminderID),
                listID: existing.listID,
                notes: action.notes ?? existing.notes,
                priority: action.priority ?? existing.priority,
                recurrence: existing.recurrence
            )
        default:
            throw AssistantFailure(message: "Unsupported reminder action.")
        }
    }

    #if BANANA_MODULE_NOTES
    static func executeNoteUpdate(_ action: AssistantAction, editedText: String) async throws {
        guard action.kind == .noteUpdate,
              let rawID = action.targetNoteID,
              let id = UUID(uuidString: rawID),
              let op = action.noteAction,
              let existing = VoiceNoteStore.shared.note(id) else {
            throw AssistantFailure(message: "Couldn’t find that note.")
        }
        switch op {
        case "archive":
            VoiceNoteStore.shared.setArchived(id, true)
        case "unarchive":
            VoiceNoteStore.shared.setArchived(id, false)
        case "append":
            let addition = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !addition.isEmpty else { throw AssistantFailure(message: "Enter text to add to the note.") }
            let base = (existing.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = base.isEmpty ? addition : "\(base)\n\n\(addition)"
            guard VoiceNoteStore.shared.updateText(id, to: combined) else {
                throw AssistantFailure(message: "Couldn’t update that note.")
            }
        case "replace":
            let replacement = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !replacement.isEmpty else { throw AssistantFailure(message: "Enter text for the note.") }
            guard VoiceNoteStore.shared.updateText(id, to: replacement) else {
                throw AssistantFailure(message: "Couldn’t update that note.")
            }
        default:
            throw AssistantFailure(message: "Unsupported note action.")
        }
    }
    #endif

    static func executeAlarm(_ action: AssistantAction, editedLabel: String) async throws {
        guard action.kind == .alarm, let op = action.alarmAction else {
            throw AssistantFailure(message: "Invalid alarm action.")
        }
        guard let store = OccurrenceStore.shared.alarms else {
            throw AssistantFailure(message: "Alarms aren’t available right now.")
        }
        switch op {
        case "create":
            guard let iso = action.start, let fire = try? Date(iso, strategy: .iso8601) else {
                throw AssistantFailure(message: "Missing alarm time.")
            }
            let label = editedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = await store.addOneOff(at: fire, label: label)
            if !ok {
                throw AssistantFailure(message: store.errorMessage ?? "Couldn’t set that alarm.")
            }
        case "cancel":
            guard let rawID = action.targetAlarmID, let id = UUID(uuidString: rawID),
                  store.cancelOneOff(id) != nil else {
                throw AssistantFailure(message: "Couldn’t cancel that alarm.")
            }
        default:
            throw AssistantFailure(message: "Unsupported alarm action.")
        }
    }

    static func executeRoutineAction(_ action: AssistantAction, now: Date = Date()) async throws {
        guard action.kind == .routineAction,
              let rawID = action.targetRoutineID,
              let id = UUID(uuidString: rawID),
              let op = action.routineAction else {
            throw AssistantFailure(message: "Invalid routine action.")
        }
        switch op {
        case "enable":
            RoutineStore.shared.setEnabled(id, true)
        case "disable":
            RoutineStore.shared.setEnabled(id, false)
        case "complete_today", "skip_today":
            await OccurrenceStore.shared.recomputeIfStale(reason: "assistant routine action")
            let occ = OccurrenceStore.shared.occurrences.first {
                $0.routineID == id && Calendar.app.isDate($0.start, inSameDayAs: now)
            }
            let key = occ?.occurrenceKey ?? "\(id.uuidString)|\(id.uuidString)|\(Occurrence.dayKey(now))"
            if op == "skip_today" {
                ExceptionStore.shared.skip(key)
            } else {
                ExceptionStore.shared.setOverride(key, .completed(at: now, scheduledStart: occ?.start))
            }
            await OccurrenceStore.shared.recompute(reason: "assistant routine \(op)")
        default:
            throw AssistantFailure(message: "Unsupported routine action.")
        }
    }

    #if BANANA_MODULE_FOOD
    static func executeTakenLog(_ action: AssistantAction, now: Date = Date()) async throws {
        guard action.kind == .takenLog,
              let items = action.takenItems, !items.isEmpty,
              let rawStatus = action.takenStatus,
              let status = SupplementLog.Status(rawValue: rawStatus) else {
            throw AssistantFailure(message: "Invalid Taken log action.")
        }
        await WellnessStore.shared.whenLoaded()
        let calendar = Calendar.app
        let targetDate: Date
        if let dayKey = action.day, let dayDate = try? AssistantLocalDay.date(dayKey, calendar: calendar) {
            targetDate = calendar.isDate(dayDate, inSameDayAs: now) ? now : dayDate
        } else {
            targetDate = now
        }
        for item in items {
            if let uuid = UUID(uuidString: item.id) {
                WellnessStore.shared.logSupplement(uuid, status: status, at: targetDate, calendar: calendar)
            }
        }
    }

    static func executeMealUpdate(_ action: AssistantAction) async throws {
        guard action.kind == .mealUpdate,
              let rawID = action.targetMealID,
              let id = UUID(uuidString: rawID),
              let op = action.mealAction else {
            throw AssistantFailure(message: "Invalid meal update action.")
        }
        await WellnessStore.shared.whenLoaded()
        switch op {
        case "delete":
            try await WellnessStore.shared.deleteMealDurably(id)
        case "update":
            let resolved = mealItems(action)
            let updatedItems = resolved.map {
                MealItem(name: $0.name, serving: $0.serving, macros: $0.macros, confidence: $0.confidence)
            }
            WellnessStore.shared.updateMeal(id: id, items: updatedItems, name: action.title)
        default:
            throw AssistantFailure(message: "Unsupported meal action.")
        }
    }
    #endif

    #if BANANA_MODULE_FOOD
    static func mealItems(_ action: AssistantAction) -> [ResolvedFoodItem] {
        (action.foods ?? []).map { food in
            let input = ExtractedFoodItem(name: food.name, quantityPhrase: food.quantity,
                estimatedCalories: 0, estimatedProteinGrams: 0, estimatedCarbGrams: 0, estimatedFatGrams: 0)
            var resolved = FoodTextExtractor.resolve(input, learned: WellnessStore.shared.learnedLookup())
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
              let source = session.source.liveMailSource,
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
        action.searchedRemote = response.searchedRemote ? true : nil
        return action
    }

    static func saveMailDraft(
        _ action: AssistantAction,
        reviewed: MailReviewedDraft,
        openInComposer: Bool
    ) async throws -> MailDraftID {
        guard action.kind == .mailDraft else {
            throw AssistantFailure(message: "Invalid email draft.")
        }
        guard action.mailAccessFingerprint == mailAccessFingerprint else {
            throw AssistantFailure(message: "Email access changed. Prepare the draft again.")
        }
        let (source, scope, _) = try await readyMailSession()
        let kind: MailDraftKind
        if let mode = action.mailDraftMode, mode != "new",
           let convText = action.mailConversationID,
           let convID = MailConversationID(text: convText),
           let msgID = action.mailMessageID {
            let message = MailMessageID(account: convID.account, message: msgID)
            switch mode {
            case "reply_all": kind = .replyAll(to: message)
            case "forward": kind = .forward(message)
            default: kind = .reply(to: message)
            }
        } else {
            kind = .new(account: action.mailAccount)
        }
        let recipients = reviewed.to + reviewed.cc + reviewed.bcc
        guard !reviewed.to.isEmpty, recipients.allSatisfy({ AssistantContactQuery.isPlausibleEmail($0) }) else {
            throw AssistantFailure(message: "Enter at least one valid recipient email address.")
        }
        guard !reviewed.subject.isEmpty else {
            throw AssistantFailure(message: "Enter a subject for this email draft.")
        }
        guard !reviewed.body.isEmpty else {
            throw AssistantFailure(message: "Enter a message body for this email draft.")
        }
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        let draft = try await source.assistantCreateAndSaveDraft(kind: kind, reviewed: reviewed, scope: scope)
        if openInComposer {
            open(.mail)
            MailApplication.shared.start()
            if let session = MailApplication.shared.session {
                if (draft.isReply || draft.isForward) && !draft.conversation.thread.hasPrefix("local:") {
                    session.send(session.pane.isActive ? .place(draft.conversation) : .open(draft.conversation))
                }
                session.begin(.continuing(draft.id))
            }
        }
        return draft.id
    }

    static func sendMailDraft(
        _ action: AssistantAction,
        reviewed: MailReviewedDraft
    ) async throws -> MailDraftID {
        let draftID = try await saveMailDraft(action, reviewed: reviewed, openInComposer: false)
        let (source, _, _) = try await readyMailSession()
        _ = source.send(draftID, MailSendOptions(hold: 5, thenDone: false))
        return draftID
    }

    static func executeMailTriage(_ action: AssistantAction) async throws -> MailReceipt? {
        guard action.kind == .mailTriage,
              let rawAction = action.mailTriageAction,
              let parsedAction = AssistantMailQuery.MailTriageRequest.Action(rawValue: rawAction),
              let targets = action.mailTargets, !targets.isEmpty else {
            throw AssistantFailure(message: "Invalid email confirmation action.")
        }
        guard action.mailAccessFingerprint == mailAccessFingerprint else {
            throw AssistantFailure(message: "Email access changed. Try the request again.")
        }
        let (source, scope, _) = try await readyMailSession()
        let conversationIDs = targets.compactMap { MailConversationID(text: $0.conversationID) }
        guard !conversationIDs.isEmpty else {
            throw AssistantFailure(message: "No matching email threads were found.")
        }
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        switch parsedAction {
        case .archive:
            return try await source.assistantApply(.done, to: conversationIDs)
        case .unarchive:
            return try await source.assistantApply(.notDone, to: conversationIDs)
        case .markRead:
            return try await source.assistantApply(.read(true), to: conversationIDs)
        case .markUnread:
            return try await source.assistantApply(.read(false), to: conversationIDs)
        case .star:
            return try await source.assistantApply(.star(true), to: conversationIDs)
        case .unstar:
            return try await source.assistantApply(.star(false), to: conversationIDs)
        case .trash:
            return try await source.assistantApply(.trash, to: conversationIDs)
        case .unsnooze:
            return try await source.assistantApply(.unsnooze, to: conversationIDs)
        case .snooze:
            guard let iso = action.mailSnoozeUntil, let date = try? Date(iso, strategy: .iso8601) else {
                throw AssistantFailure(message: "Invalid snooze date.")
            }
            return try await source.assistantApply(.snooze(until: date, ifNoReply: false), to: conversationIDs)
        case .addLabel:
            guard let labelID = action.mailTriageLabelID,
                  let account = conversationIDs.first?.account else {
                throw AssistantFailure(message: "Missing label identifier.")
            }
            return try await source.assistantApply(.label(account: account, add: [labelID], remove: []), to: conversationIDs)
        case .removeLabel:
            guard let labelID = action.mailTriageLabelID,
                  let account = conversationIDs.first?.account else {
                throw AssistantFailure(message: "Missing label identifier.")
            }
            return try await source.assistantApply(.label(account: account, add: [], remove: [labelID]), to: conversationIDs)
        case .unsubscribe:
            guard conversationIDs.count == 1,
                  let rawURL = action.mailUnsubscribeURL,
                  let url = URL(string: rawURL) else {
                throw AssistantFailure(message: "Missing one-click unsubscribe link.")
            }
            let outcome = await source.unsubscribe(conversationIDs[0], expected: url)
            switch outcome {
            case .asked: return nil
            case .failed, .unavailable:
                throw AssistantFailure(message: "Couldn’t complete the unsubscribe request.")
            }
        }
    }

    static func undoMailTriage(_ receipt: MailReceipt) async {
        guard let session = await MailApplication.shared.readySession(),
              let source = session.source.liveMailSource else { return }
        _ = source.undo(receipt)
    }

    static func cancelSentMailDraft(_ draftID: MailDraftID) async -> Bool {
        guard let session = await MailApplication.shared.readySession(),
              let source = session.source.liveMailSource else { return false }
        return await source.cancelSend(draftID)
    }

    private static func triageTitle(
        action: AssistantMailQuery.MailTriageRequest.Action,
        count: Int,
        label: String?,
        snoozeUntil: Date?
    ) -> String {
        let noun = count == 1 ? "thread" : "\(count) threads"
        switch action {
        case .archive: return "Archive \(noun)"
        case .unarchive: return "Move \(noun) to Inbox"
        case .markRead: return "Mark \(noun) read"
        case .markUnread: return "Mark \(noun) unread"
        case .star: return "Star \(noun)"
        case .unstar: return "Remove star from \(noun)"
        case .trash: return "Move \(noun) to Trash"
        case .unsnooze: return "Unsnooze \(noun)"
        case .snooze:
            if let snoozeUntil {
                return "Snooze \(noun) until \(snoozeUntil.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Snooze \(noun)"
        case .addLabel: return "Add label “\(label ?? "")” to \(noun)"
        case .removeLabel: return "Remove label “\(label ?? "")” from \(noun)"
        case .unsubscribe: return "Unsubscribe from list"
        }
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

    static func readMailAttachments(_ fields: [String: Any], frontier: Bool = false) async throws -> String {
        let request = try AssistantMailQuery.AttachmentRequest.parse(fields, frontier: frontier)
        let (source, scope, _) = try await readyMailSession()
        let evidence = try await source.assistantAttachmentEvidence(request)
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        return String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self)
    }

    static func stageMailAttachments(_ specs: [[String: Any]], into directory: URL) async throws -> [MailLiveSource.StagedMailAttachment] {
        guard !specs.isEmpty else { return [] }
        let (source, scope, _) = try await readyMailSession()
        var staged: [MailLiveSource.StagedMailAttachment] = []
        for spec in specs.prefix(4) {
            let selectionKey = (spec["selectionKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let query = (spec["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sender = (spec["sender"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let filename = (spec["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let items = try await source.stageMailAttachments(
                selectionKey: selectionKey?.isEmpty == false ? selectionKey : nil,
                query: query?.isEmpty == false ? query : nil,
                sender: sender?.isEmpty == false ? sender : nil,
                filename: filename?.isEmpty == false ? filename : nil,
                into: directory
            )
            staged.append(contentsOf: items)
        }
        guard ModuleStore.shared.includes(.email), FeatureAccessStore.shared.mailContext == scope else {
            throw AssistantFailure(message: "Email access changed. Try again.")
        }
        return staged
    }
    #endif

    static func open(_ section: AppSection, itemID: String? = nil, mailQuery: String? = nil) {
        guard !section.requiresBodyAccess || FeatureAccessStore.fitnessAllowed else { return }
        guard section != .mail || ModuleStore.shared.includes(.email) else { return }
        let shell = ShellNavigation.shared
        #if BANANA_MODULE_FOOD
        shell.state = routedState(section, itemID: itemID, from: shell.state, meals: WellnessStore.shared.meals)
        #else
        shell.state = routedState(section, itemID: itemID, from: shell.state, mealDay: { _ in nil })
        #endif
        if section == .plan, let itemID {
            let candidates = OccurrenceStore.shared.occurrences.map { occurrence in
                AssistantPlanTarget.OccurrenceCandidate(
                    id: occurrence.id,
                    start: occurrence.start,
                    isTask: occurrence.behavior == .task,
                    eventID: occurrence.meeting?.eventID,
                    reminderID: occurrence.reminderID
                )
            }
            if let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: candidates, calendar: Calendar.app) {
                PlanOpenRequests.shared.pending = target
            }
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

    private static func calendarSearch(_ query: String) async -> (results: [AssistantAction.Result], hasMore: Bool) {
        let matches = await ShellSearch.searchPlanOccurrences(query, limit: 7)
        let results = matches.prefix(6).map { occurrence in
            let date = occurrence.hasScheduledTime && occurrence.behavior != .allDay
                ? occurrence.start.formatted(date: .abbreviated, time: .shortened)
                : occurrence.start.formatted(date: .abbreviated, time: .omitted)
            return AssistantAction.Result(id: "plan:\(occurrence.id)", title: occurrence.title,
                                          detail: date, section: AppSection.plan.rawValue)
        }
        return (Array(results), matches.count > 6)
    }

    private static func search(_ query: String, scope: AssistantSearchScope) async -> (results: [AssistantAction.Result], hasMore: Bool) {
        var results: [AssistantAction.Result] = []
        var counts: [AppSection: Int] = [:]
        var hasMore = false
        func add(_ id: String, _ title: String, _ detail: String, _ section: AppSection, matched: Bool = false) {
            guard scope.includes(section), !section.requiresBodyAccess || FeatureAccessStore.fitnessAllowed else { return }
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
        if scope == .notes { return (results, hasMore) }
        #if BANANA_MODULE_FOOD
        let meals = FeatureAccessStore.fitnessAllowed ? WellnessStore.shared.meals : []
        for meal in meals.sorted(by: { $0.date > $1.date }) {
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
