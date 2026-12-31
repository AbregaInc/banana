#if os(macOS)
import AppKit
import SwiftUI

extension Notification.Name {
    static let macCalendarAction = Notification.Name("macCalendarAction")
}

extension MacKeyModifiers {
    init(flags: NSEvent.ModifierFlags) {
        var result: MacKeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        self = result
    }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if contains(.command) { result.insert(.command) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.option) { result.insert(.option) }
        if contains(.control) { result.insert(.control) }
        return result
    }
}

extension MacKeyInput {
    var keyEquivalent: KeyEquivalent {
        switch self {
        case .character(let character): KeyEquivalent(character)
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .escape: .escape
        }
    }
}

extension View {
    @ViewBuilder
    func macShortcut(_ shortcut: MacShortcut?) -> some View {
        if let shortcut {
            keyboardShortcut(shortcut.key.keyEquivalent, modifiers: shortcut.modifiers.eventModifiers)
        } else {
            self
        }
    }
}

@MainActor
extension MacCommandContext {
    static func live(
        nav: MacNavigator,
        modules: ModuleStore,
        booking: BookingCenter
    ) -> MacCommandContext {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let whatsAppEligible = modules.whatsAppEligible
        #else
        let whatsAppEligible = false
        #endif
        return MacCommandContext(
            section: nav.section,
            modules: modules.effectiveChoice,
            showsAssistant: nav.showsAssistant,
            hasOpenInspector: nav.showsDetails && nav.inspectedMeeting != nil,
            canShareBookingLink: booking.canShare,
            aiAvailable: ShellAssistant.isAvailable,
            mailAvailable: MacCommandContext.defaultMailAvailable,
            whatsAppEligible: whatsAppEligible
        )
    }
}

@MainActor
final class MacCommandCenter: ObservableObject {
    static let shared = MacCommandCenter()

    @Published var showsCommandMenu = false
    @Published var showsShortcuts = false
    @Published var lastError: String?

    func perform(_ action: MacCalendarAction) {
        let nav = MacNavigator.shared
        switch action {
        case .dayView:
            nav.section = .plan
            UserDefaults.standard.set(PlanMode.day.rawValue, forKey: "planMode")
        case .weekView:
            nav.section = .plan
            UserDefaults.standard.set(PlanMode.week.rawValue, forKey: "planMode")
        case .span(let days):
            nav.section = .plan
            if days <= 1 {
                UserDefaults.standard.set(PlanMode.day.rawValue, forKey: "planMode")
            } else if let span = MacWeekSpan(rawValue: min(days, 7)) {
                UserDefaults.standard.set(PlanMode.week.rawValue, forKey: "planMode")
                UserDefaults.standard.set(span.rawValue, forKey: "macWeekSpan")
            }
        case .nextEvent, .previousEvent:
            stepInspectedEvent(forward: action == .nextEvent)
        case .closeInspector:
            nav.closeDetails()
        case .respond(let response):
            guard nav.showsDetails, let meeting = nav.inspectedMeeting else { NSSound.beep(); return }
            Task { await reply(to: meeting, with: response) }
        case .joinNextMeeting:
            JoinMeetingHotKey.joinNext()
        case .refresh:
            NotificationCenter.default.post(name: .macForceRefreshRequested, object: nil)
        case .today, .nextPeriod, .previousPeriod, .goTo, .newEvent, .newTask, .shareAvailability:
            nav.section = .plan
            NotificationCenter.default.post(name: .macCalendarAction, object: action)
        }
    }

    func perform(
        _ action: MacCommandAction,
        openSettings: () -> Void = {},
        toggleSidebar: () -> Void = {}
    ) {
        let nav = MacNavigator.shared
        switch action {
        case .calendar(let calendarAction):
            perform(calendarAction)
        case .openSection(let section):
            nav.section = section
        case .openSettings:
            openSettings()
        case .focusSearch:
            ShellSearch.shared.focusRequests.send(true)
        case .toggleChat:
            #if BANANA_AI
            nav.togglePanel(.chat)
            #endif
        case .toggleSidebar:
            toggleSidebar()
        case .copyBookingLink:
            BookingCenter.shared.copyLink()
        case .showMorningBriefing:
            nav.showMorningBriefing = true
        case .showCommandMenu:
            #if BANANA_UNRELEASED
            if MailSession.existing?.composer?.format.requestLink() == true { return }
            #endif
            showsCommandMenu.toggle()
        case .showShortcuts:
            showsShortcuts = true
        case .reportProblem:
            ProblemReportCenter.shared.open()
        case .newItem:
            #if BANANA_UNRELEASED
            if nav.section == .mail {
                if MessagesInboxController.shared.accountScope == .whatsApp {
                    MessagesInboxController.shared.accountScope = .all
                }
                MailSession.existing?.compose()
                return
            }
            #endif
            nav.section = .plan
            NotificationCenter.default.post(name: .macNewEventRequested, object: nil)
        case .mailBack:
            #if BANANA_UNRELEASED
            MailSession.existing?.goBack()
            #endif
        case .undoToast:
            ToastCenter.shared.undo()
        }
    }

    private func stepInspectedEvent(forward: Bool) {
        let nav = MacNavigator.shared
        let meetings = OccurrenceStore.shared.occurrences
            .compactMap(\.meeting)
            .sorted { $0.start < $1.start }
        let anchor = nav.inspectedMeeting?.start ?? Date()
        let pick = forward
            ? meetings.first { $0.start > anchor }
            : meetings.last { $0.start < anchor }
        guard let pick else { NSSound.beep(); return }
        nav.section = .plan
        nav.inspect(pick, explicitly: true)
    }

    @discardableResult
    func reply(to meeting: MeetingInfo, with response: GoogleCalendarRSVP) async -> Bool {
        do {
            if response == .declined {
                try await InvitationReply.decline(meeting)
                lastError = nil
                if MacNavigator.shared.inspectedMeeting?.eventID == meeting.eventID {
                    MacNavigator.shared.closeDetails(clearSelection: true)
                }
            } else {
                try await InvitationReply.send(response, to: meeting)
                lastError = nil
                ToastCenter.shared.notify(response.confirmation(title: meeting.title))
            }
            return true
        } catch {
            lastError = error.localizedDescription
            ToastCenter.shared.notify("Couldn\u{2019}t reply: \(error.localizedDescription)")
            NSSound.beep()
            return false
        }
    }
}

@MainActor
final class MacKeyMonitor {
    static let shared = MacKeyMonitor()
    private var monitor: Any?
    private var router = MacKeyRouter()

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let nav = MacNavigator.shared
        let center = MacCommandCenter.shared
        let modifiers = MacKeyModifiers(flags: event.modifierFlags)
        let key = event.charactersIgnoringModifiers
        let inTextField = event.window?.firstResponder is NSText
        let canUndoToast = ToastCenter.shared.toast?.canUndo == true

        if modifiers == .command, key?.lowercased() == "z", canUndoToast, !inTextField {
            _ = router.route(
                section: nav.section,
                key: key,
                modifiers: modifiers,
                inTextField: inTextField,
                canUndoToast: canUndoToast
            )
            ToastCenter.shared.undo()
            return true
        }

        #if BANANA_UNRELEASED
        if event.type == .keyDown, nav.section == .mail,
           MailComposerChord.isOffered(commandMenuShown: center.showsCommandMenu,
                                       inFilePanel: event.window is NSSavePanel),
           MailKeyDispatch.handleComposerChord(event) {
            return true
        }
        if modifiers.subtracting(.shift).isEmpty, nav.section == .mail,
           MailKeyDispatch.composerWaitsForTheCaret {
            return MailKeyDispatch.handle(event)
        }
        #endif

        let isBlockedByWindowOrModal: Bool
        if let window = event.window {
            isBlockedByWindowOrModal = window.attachedSheet != nil
                || window.sheetParent != nil
                || window is NSPanel
                || center.showsCommandMenu
        } else {
            isBlockedByWindowOrModal = true
        }

        let decision = router.route(
            section: nav.section,
            key: key,
            isEscape: event.keyCode == 53,
            modifiers: modifiers,
            inTextField: inTextField,
            isBlockedByWindowOrModal: isBlockedByWindowOrModal,
            canUndoToast: canUndoToast,
            hasOpenInspector: nav.showsDetails && nav.inspectedMeeting != nil
        )

        switch decision {
        case .passThrough:
            return false
        case .undoToast:
            ToastCenter.shared.undo()
            return true
        case .delegateToMail:
            #if BANANA_UNRELEASED
            return MailKeyDispatch.handle(event)
            #else
            return false
            #endif
        case .openShortcuts:
            center.showsShortcuts = true
            return true
        case .calendar(let action):
            center.perform(action)
            return true
        case .armedPrefix:
            return true
        }
    }
}

struct MacCommandMenu: View {
    var openSettings: () -> Void = {}
    var toggleSidebar: () -> Void = {}

    @ObservedObject private var center = MacCommandCenter.shared
    @ObservedObject private var nav = MacNavigator.shared
    @ObservedObject private var modules = ModuleStore.shared
    @ObservedObject private var booking = BookingCenter.shared
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    private var context: MacCommandContext {
        MacCommandContext.live(nav: nav, modules: modules, booking: booking)
    }

    private var matches: [MacCommandDescriptor] {
        var result: [MacCommandDescriptor] = []
        if let date = CommandMenuDateParser.date(in: query) {
            result.append(
                MacCommandDescriptor(
                    id: "goto",
                    title: "Go to \(date.formatted(date: .complete, time: .omitted))",
                    symbol: "arrow.right.circle",
                    menuGroup: .goTo,
                    surfaces: [.commandMenu],
                    action: .calendar(.goTo(date))
                )
            )
        }
        let words = query.lowercased().split(separator: " ")
        result += MacCommandRegistry.commandMenuEntries(for: context).filter { command in
            words.allSatisfy { command.title.lowercased().contains($0) }
        }
        return result
    }

    private func grouped(_ items: [MacCommandDescriptor]) -> [(title: String?, rows: [(index: Int, command: MacCommandDescriptor)])] {
        let indexed = Array(items.enumerated()).map { (index: $0.offset, command: $0.element) }
        guard query.isEmpty else { return [(nil, indexed)] }
        return MacCommandMenuGroup.allCases.compactMap { group in
            let rows = indexed.filter { $0.command.menuGroup == group }
            return rows.isEmpty ? nil : (group.rawValue, rows)
        }
    }

    private func ordered(_ items: [MacCommandDescriptor]) -> [MacCommandDescriptor] {
        grouped(items).flatMap { $0.rows.map(\.command) }
    }

    var body: some View {
        let items = ordered(matches)
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                TextField("Type a command or date\u{2026}", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { run(items) }
                    .onKeyPress(.downArrow) { selection = min(selection + 1, max(items.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                    .onKeyPress(.escape) { center.showsCommandMenu = false; return .handled }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        PaletteDismissIcon(size: 14)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, DS.Space.s + DS.Space.m)
            .frame(height: 48)
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.5)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(grouped(items).enumerated()), id: \.offset) { groupIndex, group in
                            if let title = group.title {
                                Text(title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, DS.Space.m)
                                    .padding(.top, groupIndex == 0 ? DS.Space.s : DS.Space.m)
                                    .padding(.bottom, DS.Space.xs)
                            }
                            ForEach(group.rows, id: \.command.id) { row in
                                let position = items.firstIndex { $0.id == row.command.id } ?? 0
                                commandRow(row.command, selected: position == selection)
                                    .onTapGesture { selection = position; run(items) }
                                    .onHover { if $0 { selection = position } }
                                    .id(position)
                            }
                        }
                        if items.isEmpty {
                            Text("No matching commands")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, DS.Space.xxl)
                        }
                    }
                    .padding(.horizontal, DS.Space.s)
                    .padding(.top, DS.Space.xs)
                    .padding(.bottom, DS.Space.m)
                }
                .onChange(of: selection) { _, new in proxy.scrollTo(new) }
            }
            .frame(height: 334)
            .clipped()
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 0.5)
            HStack(spacing: DS.Space.l) {
                Text("\u{2191}\u{2193} Navigate")
                Text("\u{21A9} Run")
                Text("Esc Close")
                Spacer()
                Text("\(items.count) commands")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.Space.s + DS.Space.m)
            .frame(height: 28)
        }
        .frame(width: 540)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.20), radius: 22, y: 10)
        .onAppear { query = ""; selection = 0; focused = true }
        .onChange(of: query) { selection = 0 }
    }

    private func commandRow(_ command: MacCommandDescriptor, selected: Bool) -> some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: command.symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(selected ? Color.white : .secondary)
            Text(command.title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Color.white : .primary)
            Spacer(minLength: DS.Space.s)
            if let shortcut = command.commandMenuShortcut {
                KeyCombo(combo: shortcut, emphasized: selected)
            }
        }
        .padding(.horizontal, DS.Space.m)
        .frame(height: 32)
        .background(
            selected ? DS.Palette.accent : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private func run(_ items: [MacCommandDescriptor]) {
        guard items.indices.contains(selection) else { return }
        center.showsCommandMenu = false
        center.perform(items[selection].action, openSettings: openSettings, toggleSidebar: toggleSidebar)
    }
}

struct MacShortcutsSheet: View {
    @ObservedObject private var center = MacCommandCenter.shared
    @ObservedObject private var nav = MacNavigator.shared
    @ObservedObject private var modules = ModuleStore.shared
    @ObservedObject private var booking = BookingCenter.shared

    private var groups: [MacShortcutsGroupSection] {
        MacCommandRegistry.shortcutsGroups(for: MacCommandContext.live(nav: nav, modules: modules, booking: booking))
    }

    private var leftColumnGroups: [MacShortcutsGroupSection] {
        let preferred: Set<MacShortcutsGroup> = [.anywhere, .navigation, .go]
        return groups.filter { preferred.contains($0.group) }
    }

    private var rightColumnGroups: [MacShortcutsGroupSection] {
        let preferred: Set<MacShortcutsGroup> = [.anywhere, .navigation, .go]
        return groups.filter { !preferred.contains($0.group) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Keyboard Shortcuts")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 46)
            Divider()
            ScrollView {
                HStack(alignment: .top, spacing: DS.Space.l) {
                    column(leftColumnGroups)
                    column(rightColumnGroups)
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.vertical, DS.Space.m)
            }
            MacSheetFooter {
                Button("Done") { center.showsShortcuts = false }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("sheet.close")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 700, height: 744)
    }

    private func column(_ sections: [MacShortcutsGroupSection]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(section.group.rawValue)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DS.Space.xs)
                    VStack(spacing: 0) {
                        ForEach(section.entries) { entry in
                            HStack(spacing: DS.Space.m) {
                                Text(entry.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: DS.Space.s)
                                if let shortcut = entry.shortcutsDisplay {
                                    KeyCombo(combo: shortcut)
                                }
                            }
                            .padding(.horizontal, DS.Space.m)
                            .frame(height: 26)
                            if entry.id != section.entries.last?.id {
                                Divider().padding(.leading, DS.Space.m)
                            }
                        }
                    }
                    .background(
                        Color.primary.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
#endif
