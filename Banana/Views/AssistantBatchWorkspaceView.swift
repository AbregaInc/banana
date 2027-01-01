#if BANANA_AI
import SwiftUI

enum AssistantWorkspaceGroup: Identifiable {
    case single(AssistantAction)
    case batch(actions: [AssistantAction])

    var id: String {
        switch self {
        case .single(let action): return "single:\(action.id)"
        case .batch(let actions): return "batch:\(actions.map(\.id).joined(separator: ","))"
        }
    }

    static func grouped(_ actions: [AssistantAction]) -> [AssistantWorkspaceGroup] {
        var result: [AssistantWorkspaceGroup] = []
        var batchable: [AssistantAction] = []
        func flushBatchable() {
            guard !batchable.isEmpty else { return }
            if batchable.count >= 2 {
                result.append(.batch(actions: batchable))
            } else {
                result.append(.single(batchable[0]))
            }
            batchable = []
        }
        for action in actions {
            if isBatchable(action.kind) {
                batchable.append(action)
            } else {
                flushBatchable()
                result.append(.single(action))
            }
        }
        flushBatchable()
        return result
    }

    private static func isBatchable(_ kind: AssistantAction.Kind) -> Bool {
        switch kind {
        case .event, .eventCancel, .eventUpdate, .eventRsvp:
            return true
        case .meal, .mealUpdate, .mailDraft, .mailTriage, .whatsAppDraft, .whatsAppTriage,
                .note, .noteUpdate, .task, .taskUpdate, .alarm, .routineAction, .takenLog,
                .search, .navigation:
            return false
        }
    }
}

struct AssistantBatchWorkspaceView: View {
    let actions: [AssistantAction]

    @ObservedObject private var assistant = AssistantStore.shared
    @ObservedObject private var workspaceDrafts = AssistantStore.shared.workspaceDrafts
    @ObservedObject private var calendarWrites = OccurrenceStore.shared.pendingWrites
    @Environment(\.colorScheme) private var colorScheme
    @State private var excludedIDs: Set<String> = []
    @State private var selectedCalendarID: String?
    @State private var expandedEditID: String?
    @State private var showingReceiptDetails = false
    @State private var isRunningBatch = false
    @State private var completedCount = 0
    @State private var runningTotal = 0

    private var distinctKinds: [AssistantAction.Kind] {
        var seen: [AssistantAction.Kind] = []
        for action in actions where !seen.contains(action.kind) {
            seen.append(action.kind)
        }
        return seen
    }

    private var uniformKind: AssistantAction.Kind? {
        distinctKinds.count == 1 ? distinctKinds[0] : nil
    }

    private var hasNewEvents: Bool {
        actions.contains { $0.kind == .event }
    }

    private var writableCalendars: [CalendarSourceInfo] {
        OccurrenceStore.shared.writableEventCalendars
    }

    private var effectiveCalendarID: String? {
        if let selectedCalendarID, writableCalendars.contains(where: { $0.id == selectedCalendarID }) {
            return selectedCalendarID
        }
        if let preferred = actions.filter({ $0.kind == .event }).compactMap(\.calendarID).first,
           writableCalendars.contains(where: { $0.id == preferred }) {
            return preferred
        }
        return writableCalendars.first?.id
    }

    private var effectiveCalendarTitle: String? {
        if let id = effectiveCalendarID,
           let calendar = writableCalendars.first(where: { $0.id == id }) {
            return calendar.title
        }
        return actions.compactMap(\.calendarTitle).first
    }

    private func rowStatus(for action: AssistantAction) -> WorkspaceObjectHeader.Status {
        let entry = workspaceDrafts.entry(for: action)
        switch action.kind {
        case .event:
            if let opID = UUID(uuidString: action.id),
               let pending = calendarWrites.pending.first(where: { $0.input.assistantOperationID == opID }) {
                switch pending.state {
                case .writing: return .saving
                case .awaitingReadBack: return .saved
                case .failed: return .saveFailed
                }
            }
            if action.saved == true { return .saved }
            if let opID = UUID(uuidString: action.id), calendarWrites.hasAssistantReceipt(opID) {
                return .saved
            }
            return entry.eventSubmitted ? .submitted : .draft
        case .eventCancel, .eventUpdate, .eventRsvp:
            if action.saved == true { return .saved }
            switch entry.phase {
            case .draft: return .draft
            case .saving: return .saving
            case .saved: return .saved
            case .undoing: return .undoing
            case .failed: return .saveFailed
            }
        default:
            return .draft
        }
    }

    private func rowError(for action: AssistantAction) -> String? {
        if action.kind == .event,
           let opID = UUID(uuidString: action.id),
           let pending = calendarWrites.pending.first(where: { $0.input.assistantOperationID == opID }),
           pending.isFailed {
            return pending.lastError
        }
        return workspaceDrafts.entry(for: action).actionError
    }

    private var statuses: [(action: AssistantAction, status: WorkspaceObjectHeader.Status)] {
        actions.map { ($0, rowStatus(for: $0)) }
    }

    private var savedActions: [AssistantAction] {
        statuses.filter { $0.status == .saved }.map(\.action)
    }

    private var savingActions: [AssistantAction] {
        statuses.filter { $0.status == .saving || $0.status == .submitted }.map(\.action)
    }

    private var failedActions: [AssistantAction] {
        statuses.filter { $0.status == .saveFailed }.map(\.action)
    }

    private var draftActions: [AssistantAction] {
        statuses
            .filter { $0.status.isDraft }
            .map(\.action)
            .sorted { lhs, rhs in
                let lDate = lhs.start.flatMap { try? Date($0, strategy: .iso8601) } ?? .distantFuture
                let rDate = rhs.start.flatMap { try? Date($0, strategy: .iso8601) } ?? .distantFuture
                if lDate != rDate { return lDate < rDate }
                return lhs.id < rhs.id
            }
    }

    private var selectedDrafts: [AssistantAction] {
        draftActions.filter { !excludedIDs.contains($0.id) }
    }

    private var sharedTitle: String? {
        let trimmed = actions.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard trimmed.count == actions.count, let first = trimmed.first, trimmed.allSatisfy({ $0 == first }) else {
            return nil
        }
        return first
    }

    private var sharedLocation: String? {
        let locations = actions.map { ($0.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = locations.first, !first.isEmpty, locations.allSatisfy({ $0 == first }) else {
            return nil
        }
        return first
    }

    private var dateSpanSummary: String? {
        let dates = actions
            .compactMap { $0.start.flatMap { try? Date($0, strategy: .iso8601) } }
            .sorted()
        guard let first = dates.first else { return nil }
        guard let last = dates.last, !Calendar.current.isDate(first, inSameDayAs: last) else {
            return first.formatted(.dateTime.month(.abbreviated).day())
        }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private var mixedBreakdownSummary: String {
        distinctKinds.map { kind -> String in
            let n = actions.filter { $0.kind == kind }.count
            switch kind {
            case .event: return n == 1 ? "1 new event" : "\(n) new events"
            case .eventCancel: return n == 1 ? "1 cancellation" : "\(n) cancellations"
            case .eventUpdate: return n == 1 ? "1 update" : "\(n) updates"
            case .eventRsvp: return n == 1 ? "1 RSVP" : "\(n) RSVPs"
            default: return "\(n) items"
            }
        }.joined(separator: " · ")
    }

    private var savedReceiptTitle: String {
        let count = savedActions.count
        switch uniformKind {
        case .event:
            if let cal = effectiveCalendarTitle, !cal.isEmpty {
                return "\(count) events added to \(cal)"
            }
            return "\(count) events added"
        case .eventCancel:
            return "\(count) events cancelled"
        case .eventUpdate:
            return "\(count) events updated"
        case .eventRsvp:
            return "\(count) RSVPs sent"
        default:
            return "\(count) calendar changes applied"
        }
    }

    private var progressTitle: String {
        let total = max(runningTotal, savingActions.count + savedActions.count)
        let done = max(completedCount, savedActions.count)
        switch uniformKind {
        case .event: return "Adding \(min(done + 1, total)) of \(total) events…"
        case .eventCancel: return "Cancelling \(min(done + 1, total)) of \(total) events…"
        case .eventUpdate: return "Updating \(min(done + 1, total)) of \(total) events…"
        case .eventRsvp: return "Sending \(min(done + 1, total)) of \(total) RSVPs…"
        default: return "Applying \(min(done + 1, total)) of \(total) changes…"
        }
    }

    private var draftHeaderTitle: String {
        let count = draftActions.count
        switch uniformKind {
        case .event:
            if let sharedTitle { return sharedTitle }
            return "\(count) new events"
        case .eventCancel:
            if let sharedTitle { return "Cancel \(count) “\(sharedTitle)”" }
            return "Cancel \(count) events"
        case .eventUpdate:
            if let sharedTitle { return "Update \(count) “\(sharedTitle)”" }
            return "Update \(count) events"
        case .eventRsvp:
            return "\(count) invitations"
        default:
            return "Review \(count) calendar changes"
        }
    }

    private var draftHeaderSubtitle: String? {
        if uniformKind == nil { return mixedBreakdownSummary }
        if let sharedLocation { return sharedLocation }
        return nil
    }

    private var primaryButtonTitle: String {
        let count = selectedDrafts.count
        switch uniformKind {
        case .event: return "Add \(count) Event\(count == 1 ? "" : "s")"
        case .eventCancel: return "Cancel \(count) Event\(count == 1 ? "" : "s")"
        case .eventUpdate: return "Save \(count) Change\(count == 1 ? "" : "s")"
        case .eventRsvp: return "Send \(count) RSVP\(count == 1 ? "" : "s")"
        default: return "Apply \(count) Change\(count == 1 ? "" : "s")"
        }
    }

    private var accessibilityKindKey: String {
        uniformKind?.rawValue ?? "mixed"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if isRunningBatch || (!savingActions.isEmpty && draftActions.isEmpty && failedActions.isEmpty) {
                savingView
            } else if draftActions.isEmpty && failedActions.isEmpty && !savedActions.isEmpty {
                savedReceiptView
            } else if !failedActions.isEmpty && draftActions.isEmpty {
                partialFailureView
            } else {
                draftBatchView
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: shape)
        .overlay { shape.strokeBorder(cardBorderColor, lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.workspace.batch.\(accessibilityKindKey)")
    }

    private var cardSurface: Color {
        #if os(macOS)
        colorScheme == .dark ? Color.white.opacity(0.055) : Color(nsColor: .controlBackgroundColor)
        #else
        DS.Palette.page
        #endif
    }

    private var cardBorderColor: Color {
        #if os(macOS)
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.primary.opacity(0.1)
        #else
        DS.Palette.separator
        #endif
    }

    @ViewBuilder private var savingView: some View {
        HStack(spacing: DS.Space.s) {
            ProgressView()
                .controlSize(.small)
            Text(progressTitle)
                .font(.subheadline.weight(.medium))
            Spacer()
        }
        .padding(.vertical, DS.Space.xs)
    }

    @ViewBuilder private var savedReceiptView: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.body)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(savedReceiptTitle)
                        .font(.headline)
                    if let subtitle = receiptSubtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: DS.Space.s)
                Button {
                    AssistantWorkspace.open(.plan)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help("Show in Plan")
                #endif
                .accessibilityLabel("Show in Plan")
                .accessibilityIdentifier("assistant.workspace.batch.showPlan")
            }

            if showingReceiptDetails {
                Divider()
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ForEach(savedActions) { action in
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            Text(formattedRowDate(action))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if sharedTitle == nil {
                                Text(action.title)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if uniformKind == nil {
                                kindBadge(for: action.kind)
                            }
                        }
                    }
                }
            }

            HStack(spacing: DS.Space.m) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        showingReceiptDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showingReceiptDetails ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                        Text(showingReceiptDetails ? "Hide details" : "Details")
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant.workspace.batch.details")

                Spacer()

                Button("Show in Plan") {
                    AssistantWorkspace.open(.plan)
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.medium))
                .foregroundStyle(adaptiveLinkTint)
            }
        }
    }

    private var adaptiveLinkTint: Color {
        #if os(macOS)
        Color(nsColor: .linkColor)
        #else
        DS.Palette.accent
        #endif
    }

    private var receiptSubtitle: String? {
        var parts: [String] = []
        if uniformKind == nil {
            parts.append(mixedBreakdownSummary)
        } else if let sharedTitle {
            parts.append(sharedTitle)
        }
        if let span = dateSpanSummary { parts.append(span) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var partialFailureView: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                Text(savedActions.isEmpty
                     ? "\(failedActions.count) failed"
                     : "\(savedActions.count) completed, \(failedActions.count) failed")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Close") {
                    Task { await dismissBatch() }
                }
                .buttonStyle(.borderless)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: DS.Space.s) {
                ForEach(failedActions) { action in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(action.title) · \(formattedRowDate(action))")
                            .font(.subheadline.weight(.medium))
                        if let problem = rowError(for: action), !problem.isEmpty {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            HStack(spacing: DS.Space.m) {
                Button("Retry Failed (\(failedActions.count))") {
                    Task { await runBatch(on: failedActions) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || isRunningBatch)
                .accessibilityIdentifier("assistant.workspace.batch.retry")

                if !savedActions.isEmpty {
                    Button("Show in Plan") {
                        AssistantWorkspace.open(.plan)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder private var draftBatchView: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(draftHeaderTitle)
                        .font(.headline)
                        .lineLimit(2)
                    if let subtitle = draftHeaderSubtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: DS.Space.s)
                Text(savedActions.isEmpty
                     ? "\(selectedDrafts.count) of \(draftActions.count) selected"
                     : "\(savedActions.count) saved · \(selectedDrafts.count)/\(draftActions.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if hasNewEvents && writableCalendars.count > 1 {
                HStack(spacing: DS.Space.s) {
                    Text("Calendar")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("Calendar", selection: Binding(
                        get: { effectiveCalendarID ?? "" },
                        set: { selectedCalendarID = $0 }
                    )) {
                        ForEach(writableCalendars) { cal in
                            Text(cal.title).tag(cal.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("assistant.workspace.batch.calendarPicker")
                }
            }

            let rowsList = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(draftActions.enumerated()), id: \.element.id) { index, action in
                    if index > 0 { Divider() }
                    draftRow(action)
                }
            }

            if draftActions.count > 3 {
                ScrollView {
                    rowsList
                }
                .frame(maxHeight: 276)
            } else {
                rowsList
            }

            Divider()
                .padding(.horizontal, -14)

            HStack(spacing: DS.Space.s) {
                Button("Discard", role: .destructive) {
                    Task { await dismissBatch() }
                }
                #if os(macOS)
                .buttonStyle(.secondarySmall)
                #else
                .buttonStyle(.bordered)
                #endif
                .disabled(assistant.busy || isRunningBatch)
                .accessibilityIdentifier("assistant.workspace.discardAll")

                Spacer(minLength: 0)

                Button(role: uniformKind == .eventCancel ? .destructive : nil) {
                    Task { await runBatch(on: selectedDrafts) }
                } label: {
                    Text(primaryButtonTitle)
                }
                #if os(macOS)
                .buttonStyle(.primarySmall)
                #else
                .buttonStyle(.borderedProminent)
                .tint(uniformKind == .eventCancel ? .red : DS.Palette.accent)
                #endif
                .disabled(selectedDrafts.isEmpty || assistant.busy || isRunningBatch)
                .accessibilityIdentifier("assistant.workspace.addAllEvents")
            }
        }
    }

    @ViewBuilder private func kindBadge(for kind: AssistantAction.Kind) -> some View {
        let (label, symbol, tint): (String, String, Color) = {
            switch kind {
            case .event: return ("Add", "plus.circle", .green)
            case .eventCancel: return ("Remove", "minus.circle", colorScheme == .dark ? Color(red: 1.0, green: 0.42, blue: 0.39) : .red)
            case .eventUpdate: return ("Move", "arrow.right.circle", adaptiveLinkTint)
            case .eventRsvp: return ("RSVP", "envelope", adaptiveLinkTint)
            default: return (kind.rawValue.capitalized, "circle", .secondary)
            }
        }()
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
            Text(label)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tint)
        .fixedSize()
    }

    @ViewBuilder private func draftRow(_ action: AssistantAction) -> some View {
        let isSelected = !excludedIDs.contains(action.id)
        let isExpanded = expandedEditID == action.id
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Button {
                    if isSelected { excludedIDs.insert(action.id) }
                    else { excludedIDs.remove(action.id) }
                } label: {
                    #if os(macOS)
                    if isSelected {
                        Image(systemName: "checkmark.square.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, DS.Palette.accent)
                            .font(.system(size: 14, weight: .medium))
                            .padding(.top, 2)
                    } else {
                        Image(systemName: "square")
                            .foregroundStyle(Color.secondary)
                            .font(.system(size: 14, weight: .medium))
                            .padding(.top, 2)
                    }
                    #else
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.white, DS.Palette.accent)
                            .font(.body)
                            .padding(.top, 1)
                    } else {
                        Image(systemName: "circle")
                            .foregroundStyle(Color.secondary)
                            .font(.body)
                            .padding(.top, 1)
                    }
                    #endif
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "Deselect \(action.title)" : "Select \(action.title)")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                        if sharedTitle == nil || uniformKind == nil {
                            Text(action.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: DS.Space.xs)
                        if uniformKind == nil {
                            kindBadge(for: action.kind)
                        }
                    }
                    rowPrimaryDetailText(action, isSelected: isSelected)
                        .font(.footnote.monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                    if let extra = rowSecondaryDetail(action) {
                        HStack(spacing: 5) {
                            if let cal = action.calendarTitle, !cal.isEmpty {
                                Circle()
                                    .fill(calendarDotColor(for: cal))
                                    .frame(width: 6, height: 6)
                            }
                            Text(extra)
                                .font(.caption)
                                .foregroundStyle(DS.Palette.quietText)
                                .lineLimit(1)
                        }
                    }
                }

                if action.kind == .event {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            expandedEditID = isExpanded ? nil : action.id
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "pencil")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Collapse editor" : "Edit event")
                }
            }
            .padding(.vertical, 6)

            if isExpanded && action.kind == .event {
                NewCalendarEventSheet(assistantDraft: action, words: action.sourceRequest, embedded: true) {
                    workspaceDrafts.update(for: action) { $0.eventSubmitted = true }
                    expandedEditID = nil
                    Task { await assistant.markWorkspaceActionsSaved([action.id]) }
                }
                .environmentObject(OccurrenceStore.shared)
                .disabled(assistant.busy)
                .padding(.bottom, DS.Space.s)
            }
        }
    }

    private func calendarDotColor(for name: String) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo]
        let hash = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    private func rowPrimaryDetailText(_ action: AssistantAction, isSelected: Bool) -> Text {
        let muted: Color = isSelected ? .secondary : DS.Palette.quietText
        if action.kind == .eventUpdate {
            if let origStartISO = action.originalStart, let newStartISO = action.start,
               let origStart = try? Date(origStartISO, strategy: .iso8601),
               let newStart = try? Date(newStartISO, strategy: .iso8601),
               Calendar.current.isDate(origStart, inSameDayAs: newStart),
               action.originalIsAllDay != true, action.isAllDay != true {
                let dayPart = newStart.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                let oldTime = formattedClockOnly(start: origStart, endISO: action.originalEnd)
                let newTime = formattedClockOnly(start: newStart, endISO: action.end)
                if oldTime != newTime {
                    let prefix = Text("\(dayPart) · ").foregroundStyle(muted)
                    let oldPart = Text(oldTime).foregroundStyle(DS.Palette.quietText)
                    let arrow = Text(" \u{2192} ").foregroundStyle(muted)
                    let updated = Text(newTime).fontWeight(.medium).foregroundStyle(isSelected ? Color.primary : muted)
                    return Text("\(prefix)\(oldPart)\(arrow)\(updated)")
                }
            }
            let before = formattedRange(startISO: action.originalStart, endISO: action.originalEnd, isAllDay: action.originalIsAllDay ?? false)
            let after = formattedRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
            if !before.isEmpty && !after.isEmpty && before != after {
                let oldPart = Text(before).foregroundStyle(DS.Palette.quietText)
                let arrow = Text(" \u{2192} ").foregroundStyle(muted)
                let updated = Text(after).fontWeight(.medium).foregroundStyle(isSelected ? Color.primary : muted)
                return Text("\(oldPart)\(arrow)\(updated)")
            }
        }
        return Text(rowPrimaryDetail(action)).foregroundStyle(muted)
    }

    private func rowPrimaryDetail(_ action: AssistantAction) -> String {
        if action.kind == .eventUpdate {
            if let origStartISO = action.originalStart, let newStartISO = action.start,
               let origStart = try? Date(origStartISO, strategy: .iso8601),
               let newStart = try? Date(newStartISO, strategy: .iso8601),
               Calendar.current.isDate(origStart, inSameDayAs: newStart),
               action.originalIsAllDay != true, action.isAllDay != true {
                let dayPart = newStart.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                let oldTime = formattedClockOnly(start: origStart, endISO: action.originalEnd)
                let newTime = formattedClockOnly(start: newStart, endISO: action.end)
                if oldTime != newTime {
                    return "\(dayPart) · \(oldTime) → \(newTime)"
                }
            }
            let before = formattedRange(startISO: action.originalStart, endISO: action.originalEnd, isAllDay: action.originalIsAllDay ?? false)
            let after = formattedRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
            if !before.isEmpty && !after.isEmpty && before != after {
                return "\(before) → \(after)"
            }
            if let summary = action.recurrenceSummary, !summary.isEmpty {
                return "\(formattedRowDate(action)) · \(summary)"
            }
        }
        return formattedRowDate(action)
    }

    private func formattedClockOnly(start: Date, endISO: String?) -> String {
        if let endISO, let end = try? Date(endISO, strategy: .iso8601), end > start {
            let style = Date.IntervalFormatStyle(date: .omitted, time: .shortened)
            return style.format(start..<end)
        }
        return start.formatted(date: .omitted, time: .shortened)
    }

    private func rowSecondaryDetail(_ action: AssistantAction) -> String? {
        var parts: [String] = []
        if action.kind == .eventCancel || action.kind == .eventRsvp || action.kind == .eventUpdate {
            if let cal = action.calendarTitle, !cal.isEmpty { parts.append(cal) }
        }
        if action.kind == .eventUpdate || action.kind == .eventCancel {
            switch action.editScope {
            case "this_and_following": parts.append("This & following")
            case "series": parts.append("Entire series")
            default: break
            }
        }
        if sharedLocation == nil, let loc = action.location?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty {
            parts.append(loc)
        }
        if action.kind == .eventCancel, let guests = action.guestCount, guests > 0 {
            parts.append("Notifies \(guests) guest\(guests == 1 ? "" : "s")")
        }
        if action.kind == .eventRsvp, let response = action.rsvpResponse {
            switch response {
            case "accepted": parts.append("Going")
            case "declined": parts.append("Decline")
            case "tentative": parts.append("Maybe")
            default: break
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func formattedRowDate(_ action: AssistantAction) -> String {
        formattedRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
    }

    private func formattedRange(startISO: String?, endISO: String?, isAllDay: Bool) -> String {
        guard let startISO, let start = try? Date(startISO, strategy: .iso8601) else { return "" }
        if isAllDay {
            return start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + " · All day"
        }
        let dayPart = start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let clockPart = formattedClockOnly(start: start, endISO: endISO)
        return "\(dayPart) · \(clockPart)"
    }

    private func dismissBatch() async {
        let allIDs = actions.map(\.id)
        if allIDs.count == (assistant.workspace?.allActions.count ?? 0) {
            await assistant.dismissWorkspace()
        } else {
            for id in allIDs {
                await assistant.dismissWorkspace(actionID: id)
            }
        }
    }

    private func runBatch(on targets: [AssistantAction]) async {
        guard !targets.isEmpty, !isRunningBatch else { return }
        isRunningBatch = true
        runningTotal = targets.count
        completedCount = 0
        defer { isRunningBatch = false }

        var newlySavedIDs: [String] = []
        let occurrences = OccurrenceStore.shared
        let chosenCalendar = effectiveCalendarID

        for action in targets {
            switch action.kind {
            case .event:
                if let opID = UUID(uuidString: action.id),
                   let failedPending = calendarWrites.pending.first(where: { $0.input.assistantOperationID == opID && $0.isFailed }) {
                    occurrences.retryPendingWrite(failedPending.id)
                    completedCount += 1
                    newlySavedIDs.append(action.id)
                    continue
                }
                let start = action.start.flatMap { try? Date($0, strategy: .iso8601) } ?? Date()
                let end = action.end.flatMap { try? Date($0, strategy: .iso8601) } ?? start.addingTimeInterval(3_600)
                let isAllDay = action.isAllDay ?? false
                let rules: [String]? = action.recurrenceRule.map { raw in
                    [raw.uppercased().hasPrefix("RRULE:") ? raw : "RRULE:\(raw)"]
                }
                let input = CalendarEventInput(
                    title: action.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    start: start,
                    end: isAllDay ? start : end,
                    isAllDay: isAllDay,
                    location: action.location ?? "",
                    notes: action.notes ?? "",
                    url: nil,
                    availability: .busy,
                    alertMinutesBefore: nil,
                    structuredLocation: nil,
                    secondaryAlertMinutesBefore: nil,
                    recurrenceRules: rules,
                    attendees: action.guests?.isEmpty == false ? action.guests : nil,
                    assistantOperationID: UUID(uuidString: action.id),
                    googleMeetRequestID: nil
                )
                do {
                    try occurrences.createCalendarEventOptimistically(
                        input: input,
                        calendarID: chosenCalendar ?? action.calendarID
                    )
                    workspaceDrafts.update(for: action) { $0.eventSubmitted = true }
                    completedCount += 1
                    newlySavedIDs.append(action.id)
                } catch {
                    workspaceDrafts.update(for: action) {
                        $0.actionError = error.localizedDescription
                        $0.phase = .failed
                    }
                }

            case .eventCancel:
                workspaceDrafts.update(for: action) {
                    $0.phase = .saving
                    $0.actionError = nil
                }
                do {
                    let scope = calendarScope(for: action)
                    try await AssistantWorkspace.executeEventCancel(action, scope: scope)
                    workspaceDrafts.updateIfPresent(for: action.id) { $0.phase = .saved }
                    completedCount += 1
                    newlySavedIDs.append(action.id)
                } catch {
                    workspaceDrafts.updateIfPresent(for: action.id) {
                        $0.actionError = error.localizedDescription
                        $0.phase = .failed
                    }
                }

            case .eventUpdate:
                workspaceDrafts.update(for: action) {
                    $0.phase = .saving
                    $0.actionError = nil
                }
                do {
                    let scope = calendarScope(for: action)
                    try await AssistantWorkspace.executeEventUpdate(action, scope: scope)
                    workspaceDrafts.updateIfPresent(for: action.id) { $0.phase = .saved }
                    completedCount += 1
                    newlySavedIDs.append(action.id)
                } catch {
                    workspaceDrafts.updateIfPresent(for: action.id) {
                        $0.actionError = error.localizedDescription
                        $0.phase = .failed
                    }
                }

            case .eventRsvp:
                workspaceDrafts.update(for: action) {
                    $0.phase = .saving
                    $0.actionError = nil
                }
                do {
                    let choice = workspaceDrafts.entry(for: action).rsvpChoice
                    let response = GoogleCalendarRSVP(rawValue: choice) ?? .accepted
                    try await AssistantWorkspace.executeEventRSVP(action, response: response)
                    workspaceDrafts.updateIfPresent(for: action.id) { $0.phase = .saved }
                    completedCount += 1
                    newlySavedIDs.append(action.id)
                } catch {
                    workspaceDrafts.updateIfPresent(for: action.id) {
                        $0.actionError = error.localizedDescription
                        $0.phase = .failed
                    }
                }

            default:
                break
            }
        }

        if !newlySavedIDs.isEmpty {
            await assistant.markWorkspaceActionsSaved(newlySavedIDs)
        }
        let unselected = draftActions.filter { excludedIDs.contains($0.id) }.map(\.id)
        if !newlySavedIDs.isEmpty && !unselected.isEmpty {
            for id in unselected {
                await assistant.dismissWorkspace(actionID: id)
            }
        }
    }

    private func calendarScope(for action: AssistantAction) -> GoogleCalendarEventScope {
        switch workspaceDrafts.entry(for: action).scopeChoice {
        case "series": return .series
        case "this_and_following": return .thisAndFollowing
        default: return .occurrence
        }
    }
}
#endif
