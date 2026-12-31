#if BANANA_MODULE_NOTES
import AVFoundation
import Combine
import SwiftUI

struct NotesView: View {
    @Environment(\.layoutClass) private var layoutClass
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var store = VoiceNoteStore.shared
    @EnvironmentObject private var smart: SmartScheduleStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var toasts = ToastCenter.shared
    @ObservedObject private var presentation = NotesPresentation.shared
    private var search: String { presentation.filter.text }
    private var filter: LiveFilter { presentation.filter }
    private var matchTerms: [String] {
        filter.terms.compactMap { $0.field == "text" ? $0.value : nil }
    }
    private var filterBar: some View {
        PageFilterSearch(scope: "notes", filter: $presentation.filter,
                         insets: EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12)) {
            if layoutClass != .regular { shell.state.notes = [] }
        }
    }

    private var selection: UUID? {
        get { shell.state.notes.last }
        nonmutating set { shell.state.notes = newValue.map { [$0] } ?? [] }
    }

    private func pruneOpenNotes() {
        guard store.storageError == nil else { return }
        let kept = ShellState.pruned(shell.state.notes, known: Set(shell.state.notes.filter { store.note($0) != nil }))
        if kept != shell.state.notes { shell.state.notes = kept }
    }

    private var filteredNotes: [VoiceNote] {
        PendingRemovals.visible(activePage, id: { DeleteUndo.hidingID(note: $0.id) }, hiding: toasts.hiddenIDs)
    }
    private var archivedNotes: [VoiceNote] {
        PendingRemovals.visible(archivedPage, id: { DeleteUndo.hidingID(note: $0.id) }, hiding: toasts.hiddenIDs)
    }
    @State private var loadedPage: PageSnapshot?
    @State private var pageOffset = 0
    @State private var retryAttempt = 0
    @State private var isLoading = true
    @State private var showLoading = false
    @State private var pageError: String?
    private var displayedPage: PageSnapshot? {
        if loadedPage?.query == query { return loadedPage }
        if presentation.cachedPage?.query == query { return presentation.cachedPage }
        return loadedPage
    }
    private var waitingForFirstPage: Bool { isLoading && displayedPage == nil }
    private var activePage: [VoiceNote] { displayedPage?.active.rows ?? [] }
    private var archivedPage: [VoiceNote] { displayedPage?.archived.rows ?? [] }
    private var query: QueryKey {
        QueryKey(revision: store.revision, search: search, filter: filter, day: filter.interval()?.start,
                 archived: includesArchived, offset: pageOffset, retryAttempt: retryAttempt)
    }
    private var hasArchived: Bool { store.archivedCount > 0 }
    private var includesArchived: Bool { filter.value("archived") == "true" || (filter.value("archived") == nil && (smart.settings.showArchivedNotes || !filter.isEmpty)) }
    fileprivate typealias QueryKey = NotesQueryKey
    fileprivate struct PageSnapshot {
        let query: QueryKey
        let active: NoteRepository.Page
        let archived: NoteRepository.Page
    }

    @ViewBuilder private var pagingControls: some View {
        let total = max(displayedPage?.active.total ?? 0, displayedPage?.archived.total ?? 0)
        if total > 100 {
            HStack {
                Button("Previous") { pageOffset = max(0, pageOffset - 100) }
                    .disabled(pageOffset == 0)
                    .accessibilityIdentifier("notes.page.previous")
                Spacer()
                Text("\(pageOffset + 1)–\(min(pageOffset + 100, total))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Next") { pageOffset += 100 }
                    .disabled(pageOffset + 100 >= total)
                    .accessibilityIdentifier("notes.page.next")
            }
            .buttonStyle(.borderless)
            .padding()
            .background(.regularMaterial)
        }
    }

    @ViewBuilder private var archivedToggleButton: some View {
        if hasArchived {
            Button {
                smart.settings.showArchivedNotes.toggle()
            } label: {
                Label(smart.settings.showArchivedNotes ? "Hide archived" : "Show archived",
                      systemImage: smart.settings.showArchivedNotes ? "archivebox.fill" : "archivebox")
            }
            .help(smart.settings.showArchivedNotes
                  ? "Hide archived notes (applies on all your devices)"
                  : "Show archived notes (applies on all your devices)")
        }
    }

    private func shareText(for note: VoiceNote) -> String {
        if let transcript = note.transcript, !transcript.isEmpty { return transcript }
        return "Voice note recorded \(note.createdAt.formatted(.dateTime.month().day().hour().minute()))"
    }

    var body: some View {
        let _ = RenderStats.note("NotesView")
        Group {
            #if os(macOS)
            wideLayout
            #else
            if layoutClass == .regular {
                padLayout
            } else {
                phoneLayout
            }
            #endif
        }
        .safeAreaInset(edge: .top) {
            if store.storageError != nil || store.reminderWriteError != nil {
                VStack(spacing: 0) {
                    if let error = store.storageError {
                        HStack(spacing: DS.Space.s) {
                            Text(error)
                                .font(.callout)
                                .foregroundStyle(.red)
                            Spacer(minLength: DS.Space.s)
                            Button("Retry") {
                                pageError = nil
                                retryAttempt += 1
                                Task { await store.refreshFromCloud(force: true) }
                            }
                            .buttonStyle(.secondarySmall)
                            .accessibilityIdentifier("notes.storageError.retry")
                        }
                        .padding()
                        .background(.regularMaterial)
                        .accessibilityIdentifier("notes.storageError")
                    }
                    if let error = store.reminderWriteError {
                        HStack {
                            Text(error).font(.caption)
                            Spacer()
                            Button("Retry") { store.retryReminderWrites() }
                        }
                        .padding().background(.regularMaterial)
                        .accessibilityIdentifier("notes.reminderWriteBack.pending")
                    }
                }
            }
        }
        .onAppear { RenderStats.note("Notes.appear") }
        .onChange(of: filter) { _, _ in pageOffset = 0 }
        .onChange(of: includesArchived) { _, _ in pageOffset = 0 }
        .task(id: query) { [request = query] in
            #if DEBUG
            let reuseLoadedPage = !ProcessInfo.processInfo.arguments.contains("--notes-reload-on-appear")
            #else
            let reuseLoadedPage = true
            #endif
            if reuseLoadedPage && displayedPage?.query == request {
                loadedPage = displayedPage
                isLoading = false
                pageError = nil
                return
            }
            let _ = RenderStats.note("Notes.loadPage")
            isLoading = true
            pageError = nil
            let offset = request.offset
            do {
                try Task.checkCancellation()
                let active = filter.value("archived") != "true" && filter.canRun
                    ? try await store.page(search: search, archived: false, offset: offset, filter: filter)
                    : NoteRepository.Page(rows: [], total: 0)
                let archived = includesArchived && filter.canRun
                    ? try await store.page(search: search, archived: true, offset: offset, filter: filter)
                    : NoteRepository.Page(rows: [], total: 0)
                guard !Task.isCancelled else { return }
                let total = max(active.total, archived.total)
                if offset > 0 && offset >= total {
                    pageOffset = max(0, ((max(1, total) - 1) / 100) * 100)
                    return
                }
                let snapshot = PageSnapshot(query: request, active: active, archived: archived)
                loadedPage = snapshot
                presentation.cachedPage = snapshot
                pageError = nil
            } catch {
                guard !Task.isCancelled else { return }
                pageError = NotesErrorFeedback.loadErrorMessage(for: error)
            }
            isLoading = false
        }
        .task(id: isLoading && displayedPage?.query != query) {
            showLoading = false
            guard isLoading, displayedPage?.query != query else { return }
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            guard !Task.isCancelled else { return }
            showLoading = true
        }
        .overlay {
            if showLoading && isLoading && pageError == nil && filteredNotes.isEmpty && archivedNotes.isEmpty {
                ProgressView("Loading notes…")
            }
            if let pageError {
                ContentUnavailableView {
                    Label("Couldn\u{2019}t load notes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(pageError)
                } actions: {
                    Button("Try again") {
                        self.pageError = nil
                        retryAttempt += 1
                    }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("notes.error.retry")
                }
                .accessibilityIdentifier("notes.error")
            }
        }
        .sheet(item: Binding(
            get: { shell.state.noteComposer.map(NoteComposerTarget.init(id:)) },
            set: { shell.state.noteComposer = $0?.id }
        )) { target in
            NoteComposer(target: target.id)
        }
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.arguments.contains("--note-composer") {
                shell.state.noteComposer = NoteComposer.new
            }
        }
        #endif
    }

    private func writeNote() {
        shell.state.noteComposer = NoteComposer.new
    }

    #if os(iOS)
    private var noteSelectionBinding: Binding<UUID?> {
        Binding(
            get: { shell.state.notes.last },
            set: { shell.state.notes = $0.map { [$0] } ?? [] }
        )
    }

    @ViewBuilder private func noteLink(_ note: VoiceNote) -> some View {
        if layoutClass == .regular {
            VoiceNoteRow(note: note, terms: matchTerms)
                .tag(note.id)
        } else {
            NavigationLink(value: note.id) {
                VoiceNoteRow(note: note, terms: matchTerms)
            }
        }
    }

    private var phoneLayout: some View {
        NavigationStack(path: $shell.state.notes) { notesList }
    }

    private var padLayout: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            padNotesSidebar
                .environment(\.shellFieldInDetail, true)
                .navigationSplitViewColumnWidth(min: 340, ideal: 380, max: 440)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack {
                Group {
                    if let id = shell.state.notes.last, store.note(id) != nil {
                        VoiceNoteDetailView(noteID: id).id(id)
                    } else {
                        ContentUnavailableView("No note open", systemImage: "note.text")
                    }
                }
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                .shellDetailToolbar()
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: filteredNotes.first?.id, initial: true) { _, firstID in
            if shell.state.notes.isEmpty, let id = firstID ?? archivedNotes.first?.id {
                shell.state.notes = [id]
            }
        }
    }

    private var padNotesSidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Space.xs) {
                if filteredNotes.isEmpty && archivedNotes.isEmpty {
                    if NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: waitingForFirstPage, pageError: pageError) {
                        emptyState
                            .padding(.top, DS.Space.xxl)
                    }
                } else {
                    if !filteredNotes.isEmpty {
                        if !archivedNotes.isEmpty {
                            Text("Notes")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DS.Palette.quietText)
                                .padding(.horizontal, DS.Space.m)
                                .padding(.top, DS.Space.s)
                                .padding(.bottom, DS.Space.xs)
                        }
                        ForEach(filteredNotes) { note in
                            padSidebarRow(note, archived: false)
                        }
                    }
                    if !archivedNotes.isEmpty {
                        Text("Archived")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(DS.Palette.quietText)
                            .padding(.horizontal, DS.Space.m)
                            .padding(.top, DS.Space.l)
                            .padding(.bottom, DS.Space.xs)
                        ForEach(archivedNotes) { note in
                            padSidebarRow(note, archived: true)
                        }
                    }
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.s)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .shellBottomBarClearance()
        .safeAreaInset(edge: .top) { filterBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { pagingControls }
        .pageNavigationTitle("Notes")
        .shellPageTitle("Notes")
        .onChange(of: store.revision, initial: true) { _, _ in pruneOpenNotes() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ReviewToolbarItem(section: .notes)
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: writeNote) {
                    Image(systemName: "square.and.pencil")
                }
                .tint(.primary)
                .accessibilityLabel("New note")
                .accessibilityIdentifier("notes.write.toolbar")
            }
            ToolbarItem(placement: .topBarTrailing) {
                MoreMenu { archivedToggleButton }
            }
        }
        .addMenu(identifier: "notes.add") {
            Button { store.beginCapture(kind: .podcastCapture) } label: {
                Label("Record", systemImage: "mic.fill")
            }
            .accessibilityIdentifier("notes.capture")
            Button(action: writeNote) {
                Label("Write", systemImage: "square.and.pencil")
            }
            .accessibilityIdentifier("notes.write")
        }
        .onAdd(.recordNote, .writeNote) { kind in
            if kind == .recordNote { store.beginCapture(kind: .podcastCapture) } else { writeNote() }
        }
        .task { await store.refreshFromCloud() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await store.refreshFromCloud() }
        }
    }

    private func padSidebarRow(_ note: VoiceNote, archived: Bool) -> some View {
        let isSelected = shell.state.notes.last == note.id
        let selectedFill = colorScheme == .dark
            ? Color(uiColor: .tertiarySystemGroupedBackground)
            : Color(uiColor: .secondarySystemGroupedBackground)
        return Button {
            shell.state.notes = [note.id]
        } label: {
            VoiceNoteRow(note: note, terms: matchTerms)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, DS.Space.s)
                .background(
                    isSelected ? selectedFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                )
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            if archived {
                Button { store.setArchived(note.id, false) } label: {
                    Label("Unarchive", systemImage: "tray.and.arrow.up")
                }
            } else {
                Button { store.setArchived(note.id, true) } label: {
                    Label("Archive", systemImage: "archivebox")
                }
            }
            Button { UIPasteboard.general.string = shareText(for: note) } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            ShareLink(item: shareText(for: note)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                DeleteUndo.note(note, in: store)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var notesList: some View {
            List(selection: layoutClass == .regular ? noteSelectionBinding : nil) {
                if filteredNotes.isEmpty && archivedNotes.isEmpty {
                    if NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: waitingForFirstPage, pageError: pageError) {
                        emptyState
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } else {
                    if !filteredNotes.isEmpty {
                    Section {
                        ForEach(filteredNotes) { note in
                            noteLink(note)
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = shareText(for: note)
                                } label: {
                                    Label("Copy", systemImage: "doc.on.doc")
                                }
                                Button {
                                    store.setArchived(note.id, true)
                                } label: {
                                    Label("Archive", systemImage: "archivebox")
                                }
                                ShareLink(item: shareText(for: note)) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    DeleteUndo.note(note, in: store)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                        .onDelete { offsets in
                            offsets.map { filteredNotes[$0] }.forEach { DeleteUndo.note($0, in: store) }
                        }
                    } header: {
                        if !archivedNotes.isEmpty { Text("Notes") }
                    }
                    }
                    if !archivedNotes.isEmpty {
                        Section("Archived") {
                            ForEach(archivedNotes) { note in
                                noteLink(note)
                                .contextMenu {
                                    Button {
                                        store.setArchived(note.id, false)
                                    } label: {
                                        Label("Unarchive", systemImage: "tray.and.arrow.up")
                                    }
                                    Button {
                                        UIPasteboard.general.string = shareText(for: note)
                                    } label: {
                                        Label("Copy", systemImage: "doc.on.doc")
                                    }
                                    ShareLink(item: shareText(for: note)) {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                    }
                                    Button(role: .destructive) {
                                        DeleteUndo.note(note, in: store)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .shellBottomBarClearance()
            .safeAreaInset(edge: .top) { filterBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { pagingControls }
            .pageNavigationTitle("Notes")
            .shellPageTitle("Notes")
            .navigationDestination(for: UUID.self) { VoiceNoteDetailView(noteID: $0) }
            .onChange(of: store.revision, initial: true) { _, _ in pruneOpenNotes() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ReviewToolbarItem(section: .notes)
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: writeNote) {
                        Image(systemName: "square.and.pencil")
                    }
                    .tint(.primary)
                    .accessibilityLabel("New note")
                    .accessibilityIdentifier("notes.write.toolbar")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    MoreMenu { archivedToggleButton }
                }
            }
            .addMenu(identifier: "notes.add") {
                Button { store.beginCapture(kind: .podcastCapture) } label: {
                    Label("Record", systemImage: "mic.fill")
                }
                .accessibilityIdentifier("notes.capture")
                Button(action: writeNote) {
                    Label("Write", systemImage: "square.and.pencil")
                }
                .accessibilityIdentifier("notes.write")
            }
            .onAdd(.recordNote, .writeNote) { kind in
                if kind == .recordNote { store.beginCapture(kind: .podcastCapture) } else { writeNote() }
            }
            .task { await store.refreshFromCloud() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await store.refreshFromCloud() }
            }
    }

    #endif

    #if os(macOS)
    private var wideLayout: some View {
        Group {
            #if os(macOS)
            NavigationStack { wideContent }
            #else
            wideContent
            #endif
        }
    }

    private var wideContent: some View {
            WorkspaceColumns {
                VStack(spacing: 0) {
                    filterBar
                    if filteredNotes.isEmpty && archivedNotes.isEmpty {
                        if NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: waitingForFirstPage, pageError: pageError) {
                            emptyState
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(filteredNotes.enumerated()), id: \.element.id) { index, note in
                                    let isSelected = selection == note.id
                                    let nextSelected = filteredNotes.indices.contains(index + 1) && selection == filteredNotes[index + 1].id
                                    Button {
                                        selection = note.id
                                    } label: {
                                        VoiceNoteRow(note: note, terms: matchTerms)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(
                                                isSelected ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(shareText(for: note), forType: .string)
                                        } label: {
                                            Label("Copy", systemImage: "doc.on.doc")
                                        }
                                        Button {
                                            store.setArchived(note.id, true)
                                        } label: {
                                            Label("Archive", systemImage: "archivebox")
                                        }
                                        ShareLink(item: shareText(for: note)) {
                                            Label("Share", systemImage: "square.and.arrow.up")
                                        }
                                        Button(role: .destructive) {
                                            DeleteUndo.note(note, in: store)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    if index + 1 < filteredNotes.count && !isSelected && !nextSelected {
                                        Divider().padding(.horizontal, 10)
                                    }
                                }
                                if !archivedNotes.isEmpty {
                                    Text("Archived")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.top, 12)
                                        .padding(.bottom, 4)
                                    ForEach(Array(archivedNotes.enumerated()), id: \.element.id) { index, note in
                                        let isSelected = selection == note.id
                                        let nextSelected = archivedNotes.indices.contains(index + 1) && selection == archivedNotes[index + 1].id
                                        Button {
                                            selection = note.id
                                        } label: {
                                            VoiceNoteRow(note: note, terms: matchTerms)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 8)
                                                .background(
                                                    isSelected ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                )
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button {
                                                store.setArchived(note.id, false)
                                            } label: {
                                                Label("Unarchive", systemImage: "tray.and.arrow.up")
                                            }
                                            Button(role: .destructive) {
                                                DeleteUndo.note(note, in: store)
                                            } label: {
                                                Label("Delete", systemImage: "trash")
                                            }
                                        }
                                        if index + 1 < archivedNotes.count && !isSelected && !nextSelected {
                                            Divider().padding(.horizontal, 10)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        }
                        .accessibilityIdentifier("notes.list")
                    }
                    pagingControls
                }
                .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
            .pageNavigationTitle("Notes")
            .macToolbarStatus { syncIndicator }
            .macToolbarActions {
                Button {
                    if store.isRecording {
                        store.finishCapture()
                    } else {
                        store.beginCapture(kind: .general)
                    }
                } label: {
                    Label(store.isRecording ? "Stop" : "Record",
                          systemImage: store.isRecording ? "stop.circle.fill" : "mic.fill")
                }
                .help(store.isRecording ? "Stop recording" : "Record a voice note")
                .accessibilityIdentifier("notes.capture")
                Button(action: writeNote) {
                    Label("New note", systemImage: "square.and.pencil")
                }
                .help("Write a note")
                .accessibilityIdentifier("notes.toolbar.write")
                MoreMenu(identifier: "notes.toolbar.more") {
                    archivedToggleButton
                    refreshNotesButton
                }
            }
            .navigationBarTitleDisplayMode(.inline)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 400)
            } detail: {
                Group {
                    if let selection,
                       store.note(selection) != nil {
                        VoiceNoteDetailView(noteID: selection)
                            .id(selection)
                    } else {
                        ContentUnavailableView {
                            Label("Select a note", systemImage: "quote.bubble")
                        } description: {
                            Text("Review the thought, what was playing, and the passage that prompted it.")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .task {
                await store.refreshFromCloud()
                if selection == nil { selection = filteredNotes.first?.id }
            }
            .onChange(of: (filteredNotes + archivedNotes).map(\.id), initial: true) { _, ids in
                guard !isLoading else { return }
                if selection == nil || selection.map({ store.note($0) == nil }) == true {
                    selection = ids.first
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await store.refreshFromCloud() }
            }
    }

    private var refreshNotesButton: some View {
        Button {
            Task { await store.refreshFromCloud(force: true) }
        } label: {
            Label("Refresh notes", systemImage: "arrow.clockwise")
        }
        .disabled(store.syncState == .syncing)
    }

    #endif

    @ViewBuilder private var syncIndicator: some View {
        switch store.syncState {
        case .syncing:
            ProgressView().controlSize(.small).help("Syncing notes from iCloud")
        case .synced:
            Image(systemName: "icloud.and.arrow.down.fill")
                .foregroundStyle(DS.Palette.success)
                .help("Notes are current")
        case .unavailable:
            Image(systemName: "icloud.slash")
                .foregroundStyle(.secondary)
                .help(NotesSyncIndicatorText.unavailableHelp)
        case .idle:
            EmptyView()
        }
    }

    private var emptyState: some View {
        let state = NotesEmptyState.resolve(
            search: search,
            hasArchived: hasArchived && store.archivedCount == store.noteCount,
            showingArchived: includesArchived,
            isFiltered: !filter.isEmpty
        )
        return ContentUnavailableView {
            Label(state.title, systemImage: state.showsShowArchivedButton ? "archivebox" : "quote.bubble")
        } description: {
            if let description = state.description { Text(description) }
        } actions: {
            if state.showsShowArchivedButton {
                archivedToggleButton
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("notes.empty.showArchived")
            } else if state.showsWriteButton {
                Button("Write a note", action: writeNote)
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("notes.empty.write")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }
}

@MainActor
extension NotesView {
    @MainActor static func search(_ words: String) {
        NotesPresentation.shared.filter = words.isEmpty ? LiveFilter(scope: "notes") : LiveFilterParser.parse(words, scope: "notes")
        ShellSearch.shared.setWords(words, for: "notes")
    }
}

private final class NotesPresentation: ObservableObject {
    static let shared = NotesPresentation()
    @Published var filter = LiveFilter(scope: "notes")
    var offsets: [UUID: CGFloat] = [:]
    var cachedPage: NotesView.PageSnapshot?
}

private struct VoiceNoteRow: View {
    let note: VoiceNote
    let terms: [String]
    @Environment(\.dynamicTypeSize) private var typeSize

    private var contextLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
            : AnyLayout(HStackLayout(spacing: DS.Space.xs))
    }

    private func marked(_ text: String) -> Text {
        guard !terms.isEmpty else { return Text(text) }
        var label = AttributedString(text)
        for match in VoiceNote.visibleMatches(in: text, terms: terms) {
            guard let range = Range(match, in: label) else { continue }
            label[range].backgroundColor = Color.yellow.opacity(0.35)
            label[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            marked(note.kind == .meeting ? note.displayHeader : note.displayTitle)
                .font(.body.weight(.medium))
                .foregroundStyle(note.status == .transcribed ? .primary : .secondary)
                .lineLimit(3)
            if note.kind == .meeting {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    Image(systemName: "calendar")
                    marked(note.context?.eventTitle ?? "Meeting note")
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    if note.summary != nil {
                        Image(systemName: "sparkles")
                            .foregroundStyle(DS.Palette.accent)
                    }
                }
                .font(.caption)
                .foregroundStyle(DS.Palette.quietText)
            } else if let context = note.context {
                contextLayout {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                        Image(systemName: "headphones")
                        marked(context.episodeTitle ?? context.podcastTitle ?? "Podcast")
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    }
                    if let timestamp = context.timestamp {
                        let clock = VoiceNote.Context.clock(timestamp)
                        Text(typeSize.isAccessibilitySize ? clock : "· " + clock).fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(DS.Palette.quietText)
            }
            let date = note.createdAt.formatted(date: .abbreviated, time: .shortened)
            ViewThatFits(in: .horizontal) {
                if let source = note.source {
                    Text(date + " · " + source.title).fixedSize()
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(date)
                        Text(source.title)
                    }
                } else {
                    Text(date)
                }
            }
            .font(.caption)
            .foregroundStyle(DS.Palette.quietText)
        }
        .padding(.vertical, 5)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityIdentifier("notes.row.\(note.id.uuidString)")
    }

}

private struct VoiceNoteDetailView: View {
    let noteID: UUID

    @ObservedObject private var store = VoiceNoteStore.shared
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: PodcastLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var audioPlayer: AVAudioPlayer?
    @State private var playing = false
    @State private var loadingAudio = false
    @State private var audioFetchTask: Task<Void, Never>?
    @State private var audioFetchID: UUID?
    @State private var audioError: String?
    @State private var lastAudioTargetSecond: Int?
    @State private var contextError: String?
    @State private var seekRevision = 0
    @State private var hasPlayableAudio = false
    @State private var turnsCache = SpeakerTurnsCache()
    @State private var position: ScrollPosition
    @State private var notesDraft: PersonalNotesDraftState
    @State private var renamingSpeakerID: Int?
    @State private var speakerNameDraft = ""
    #if BANANA_AI
    @State private var askingBanana = false
    #endif
    #if BANANA_AI && BANANA_FEATURE_VOICE
    @State private var summarizing = false
    @State private var summaryError: String?
    #endif

    init(noteID: UUID) {
        self.noteID = noteID
        _position = State(initialValue: ScrollPosition(y: NotesPresentation.shared.offsets[noteID] ?? 0))
        _notesDraft = State(initialValue: PersonalNotesDraftState(draft: VoiceNoteStore.shared.note(noteID)?.userNotes ?? ""))
    }

    private var note: VoiceNote? { store.note(noteID) }

    var body: some View {
        Group {
            if let note {
                let turns = turnsCache.turns(for: note)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        detailHeader(note, canPlayAudio: hasPlayableAudio)
                        #if BANANA_AI && BANANA_FEATURE_VOICE
                        summarySection(note, turns: turns)
                        #endif
                        if note.displaysAsWrittenNote, let text = note.transcript, !text.isEmpty {
                            Text(text)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("notes.writtenBody")
                            personalNotesSection(note)
                        } else {
                            personalNotesSection(note)
                            transcript(note, turns: turns, canPlayAudio: hasPlayableAudio)
                        }
                        if let context = note.context,
                           context.episodeID != nil || context.podcastTitle != nil || context.transcriptExcerpt != nil {
                            contextCard(context)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .shellBottomBarClearance()
                .accessibilityIdentifier("notes.detail.\(noteID.uuidString)")
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) {
                    max(0, $0.contentOffset.y + $0.contentInsets.top).rounded()
                } action: { _, offset in
                    NotesPresentation.shared.offsets[noteID] = offset
                }
                .background(Color(uiColor: .systemGroupedBackground))
                #if os(iOS)
                .navigationTitle("Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .automatic) { noteActions(note) }
                }
                #endif
                .onAppear {
                    notesDraft.syncFromStoreIfSafe(note.userNotes, storageError: store.storageError)
                    hasPlayableAudio = canPlayAudio(note)
                }
                .onChange(of: note.id) { _, _ in
                    notesDraft.resetForNote(store.note(noteID)?.userNotes)
                    cancelAudioFetch()
                    audioPlayer?.stop()
                    audioPlayer = nil
                    playing = false
                    seekRevision &+= 1
                    audioError = nil
                    lastAudioTargetSecond = nil
                    contextError = nil
                    hasPlayableAudio = canPlayAudio(note)
                }
                .onChange(of: note.audioFilename) { _, _ in
                    hasPlayableAudio = canPlayAudio(note)
                }
                .alert(
                    "Rename speaker",
                    isPresented: Binding(
                        get: { renamingSpeakerID != nil },
                        set: { if !$0 { renamingSpeakerID = nil } }
                    )
                ) {
                    TextField("Name", text: $speakerNameDraft)
                    Button("Save") {
                        if let speakerID = renamingSpeakerID {
                            store.renameSpeaker(note.id, speaker: speakerID, name: speakerNameDraft)
                        }
                        renamingSpeakerID = nil
                    }
                    Button("Cancel", role: .cancel) { renamingSpeakerID = nil }
                }
                #if BANANA_AI
                .sheet(isPresented: $askingBanana) {
                    AssistantView(showsDoneButton: true, initialNoteID: note.id, initialNoteTitle: note.displayHeader)
                    #if os(macOS)
                        .frame(minWidth: 480, minHeight: 540)
                    #endif
                }
                #endif
            } else {
                ContentUnavailableView("Note unavailable", systemImage: "quote.bubble")
            }
        }
        .onDisappear {
            cancelAudioFetch()
            audioPlayer?.stop()
            playing = false
            turnsCache.invalidate()
        }
    }

    private func noteActions(_ note: VoiceNote) -> some View {
        PageMenu {
            Button { ShellNavigation.shared.state.noteComposer = note.id.uuidString } label: {
                Label(note.displaysAsWrittenNote ? "Edit note" : "Edit text", systemImage: "pencil")
            }
            .accessibilityIdentifier("notes.edit")
            ShareLink(item: shareText(note)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                DeleteUndo.note(note, in: store)
                dismiss()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .accessibilityIdentifier("notes.delete")
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.primary)
        }
        .tint(.primary)
        .accessibilityLabel("More")
        .accessibilityIdentifier("notes.more")
    }

    @ViewBuilder private func detailHeader(_ note: VoiceNote, canPlayAudio: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if note.kind == .meeting {
                HStack(spacing: 8) {
                    Label(note.displayHeader, systemImage: "calendar")
                        .font(.headline)
                    Spacer(minLength: 0)
                    if let eventStart = note.context?.eventStart {
                        Text(eventStart.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if let attendees = note.context?.attendees, !attendees.isEmpty {
                    Text(attendees.joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Label("\(sourceLabel(note)) · \(note.createdAt.formatted(date: .abbreviated, time: .shortened))",
                      systemImage: sourceIcon(note))
                    .lineLimit(1)
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.quietText)
                #if os(macOS)
                Spacer(minLength: DS.Space.s)
                noteActions(note)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("Note actions")
                #endif
            }

            HStack(spacing: DS.Space.m) {
                if canPlayAudio {
                    Button { toggleAudio(note) } label: {
                        if loadingAudio {
                            HStack(spacing: DS.Space.s) {
                                ProgressView().controlSize(.small)
                                Text("Downloading audio…")
                            }
                        } else {
                            Label(playing ? "Pause recording" : "Play recording",
                                  systemImage: playing ? "pause.fill" : "play.fill")
                        }
                    }
                    .buttonStyle(.primary)
                    .disabled(loadingAudio)
                    .accessibilityIdentifier("note.audio.play")
                }
                #if BANANA_AI
                Button { askingBanana = true } label: {
                    Label("Ask Banana", systemImage: "sparkle")
                }
                .buttonStyle(.secondary)
                .tint(.primary)
                .accessibilityIdentifier("note.askBanana")
                #endif
            }

            if let audioError {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(audioError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer(minLength: DS.Space.s)
                    Button("Retry") {
                        retryAudioPlayback(note)
                    }
                    .buttonStyle(.secondarySmall)
                    .disabled(loadingAudio)
                    .accessibilityIdentifier("note.audio.retry")
                }
                .padding(DS.Space.m)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("note.audio.error")
            }

            if canPlayAudio, let audioPlayer, audioPlayer.duration > 0 {
                VoiceNoteAudioScrubber(
                    audioPlayer: audioPlayer,
                    playing: $playing,
                    seekRevision: seekRevision
                )
            }
        }
    }

    #if BANANA_AI && BANANA_FEATURE_VOICE
    @ViewBuilder private func summarySection(_ note: VoiceNote, turns: [SpeakerTurnLine]) -> some View {
        let hasTranscript = !turns.isEmpty || !(note.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if note.summary != nil || hasTranscript {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Summary")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if hasTranscript {
                        Button {
                            Task { await summarizeNote(note) }
                        } label: {
                            if summarizing {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(note.summary == nil ? "Summarize" : "Refresh")
                            }
                        }
                        .disabled(summarizing)
                        .buttonStyle(.secondarySmall)
                        .accessibilityIdentifier("note.summarize")
                    }
                }
                if let summary = note.summary {
                    Text(summary.overview)
                        .font(.body)
                        .textSelection(.enabled)
                    groundedList(title: "Decisions", items: summary.decisions, note: note)
                    groundedList(title: "Commitments", items: summary.commitments, note: note)
                    groundedList(title: "Action items", items: summary.actionItems, note: note)
                }
                if let summaryError {
                    Text(summaryError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding(DS.Space.l)
            .dsCard()
        }
    }

    @ViewBuilder private func groundedList(title: String, items: [GroundedItem], note: VoiceNote) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let speaker = item.speaker, !speaker.isEmpty {
                            Text(speaker)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.Palette.accent)
                        }
                        Text(item.text)
                            .font(.subheadline)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                        if let ts = item.timestamp {
                            Button(VoiceNote.Context.clock(ts)) {
                                playFromTimestamp(note, second: Int(ts.rounded(.down)))
                            }
                            .font(.caption.monospacedDigit())
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func summarizeNote(_ note: VoiceNote) async {
        summarizing = true
        summaryError = nil
        defer { summarizing = false }
        do {
            let summary = try await MeetingIntelligenceRunner.summarize(note: note)
            store.updateSummary(note.id, summary: summary)
        } catch {
            summaryError = error.localizedDescription
        }
    }
    #endif

    private func personalNotesSection(_ note: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Personal notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.Palette.quietText)
            ZStack(alignment: .topLeading) {
                if notesDraft.draft.isEmpty {
                    Text("Add personal notes\u{2026}")
                        .font(.body)
                        .foregroundStyle(DS.Palette.quietText)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
                TextEditor(text: Binding(
                    get: { notesDraft.draft },
                    set: { text in notesDraft.edit(text) { store.updateUserNotes(note.id, to: $0) } }
                ))
                .font(.body)
                .frame(minHeight: 88)
                .scrollContentBackground(.hidden)
                .padding(8)
                .accessibilityIdentifier("note.userNotes")
            }
            #if os(iOS)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
            }
            #else
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            }
            #endif
            if let error = notesDraft.saveError {
                HStack(spacing: DS.Space.s) {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                    Spacer(minLength: DS.Space.s)
                    Button("Retry") {
                        notesDraft.retry { store.updateUserNotes(note.id, to: $0) }
                    }
                    .buttonStyle(.secondarySmall)
                    .accessibilityIdentifier("note.userNotes.retry")
                }
                .padding(DS.Space.m)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("note.userNotes.error")
            }
        }
    }

    private func sourceLabel(_ note: VoiceNote) -> String {
        if note.displaysAsWrittenNote { return note.source.map { "Written on \($0.title)" } ?? "Written" }
        return note.source?.title ?? "Captured note"
    }

    @ViewBuilder private func transcript(_ note: VoiceNote, turns: [SpeakerTurnLine], canPlayAudio: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text(note.displaysAsWrittenNote ? "Note" : "Transcript")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.Palette.quietText)
            if !turns.isEmpty {
                ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if canPlayAudio {
                            Button(VoiceNote.Context.clock(TimeInterval(turn.second))) {
                                playFromTimestamp(note, second: turn.second)
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(DS.Palette.quietText)
                            .buttonStyle(.plain)
                            .disabled(loadingAudio)
                        } else {
                            Text(VoiceNote.Context.clock(TimeInterval(turn.second)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(DS.Palette.quietText)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            if let speakerID = turn.speakerID {
                                Button(turn.speaker) {
                                    speakerNameDraft = note.speakerNames?[speakerID] ?? turn.speaker
                                    renamingSpeakerID = speakerID
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.Palette.link)
                                .buttonStyle(.plain)
                            }
                            Text(turn.text)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(note.displayTitle)
                    .font(.title2.weight(.medium))
                    .textSelection(.enabled)
            }
            if note.status == .failed {
                Button("Retry transcription") { store.retry(note.id) }
                    .buttonStyle(.secondary)
            }
        }
    }

    private func contextCard(_ context: VoiceNote.Context) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What prompted it")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.Palette.quietText)
            if let podcast = context.podcastTitle {
                Text(podcast)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Palette.link)
            }
            if let episode = context.episodeTitle {
                Text(episode).font(.title3.weight(.semibold))
            }
            if let excerpt = context.transcriptExcerpt, !excerpt.isEmpty {
                Text("“\(excerpt)”")
                    .font(.body)
                    .foregroundStyle(DS.Palette.quietText)
                    .italic()
                    .textSelection(.enabled)
            }
            if context.episodeID != nil {
                Button { playFromContext(context) } label: {
                    Label(context.timestamp.map {
                        "Play from \(VoiceNote.Context.clock($0))"
                    } ?? "Play episode", systemImage: "play.circle.fill")
                }
                .buttonStyle(.primary)
            }
            if let contextError {
                Label(contextError, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("note.context.error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.l)
        .dsCard()
    }

    private func canPlayAudio(_ note: VoiceNote) -> Bool {
        guard !note.isWritten else { return false }
        if store.hasAudio(for: note) { return true }
        return SpaceSyncFlag.isOn && store.audioURL(for: note) != nil
    }

    private func cancelAudioFetch() {
        audioFetchTask?.cancel()
        audioFetchTask = nil
        audioFetchID = nil
        loadingAudio = false
    }

    private func retryAudioPlayback(_ note: VoiceNote) {
        if let second = lastAudioTargetSecond {
            playFromTimestamp(note, second: second)
        } else {
            toggleAudio(note)
        }
    }

    private func fetchAndPlayAudio(_ note: VoiceNote, targetSecond: Int?) {
        guard audioFetchTask == nil else {
            if let targetSecond { lastAudioTargetSecond = max(0, targetSecond) }
            return
        }
        let fetchID = UUID()
        audioFetchID = fetchID
        loadingAudio = true
        audioError = nil
        lastAudioTargetSecond = targetSecond.map { max(0, $0) }
        audioFetchTask = Task { @MainActor in
            defer {
                if audioFetchID == fetchID {
                    loadingAudio = false
                    audioFetchTask = nil
                    audioFetchID = nil
                }
            }
            let fetched = await store.ensureAudio(for: note)
            guard !Task.isCancelled else { return }
            hasPlayableAudio = fetched != nil || canPlayAudio(note)
            guard let fetched else {
                audioError = NotesAudioFeedback.downloadFailedMessage
                return
            }
            do {
                let player = try AVAudioPlayer(contentsOf: fetched)
                audioPlayer = player
                startPlayback(player, at: lastAudioTargetSecond)
            } catch {
                playing = false
                audioError = NotesAudioFeedback.playbackErrorMessage(for: error)
            }
        }
    }

    private func startPlayback(_ player: AVAudioPlayer, at targetSecond: Int?) {
        if let targetSecond {
            let clamped = min(TimeInterval(max(0, targetSecond)), max(0, player.duration - 0.1))
            player.currentTime = clamped
        } else if player.currentTime >= player.duration {
            player.currentTime = 0
        }
        seekRevision &+= 1
        if player.play() {
            playing = true
            audioError = nil
        } else {
            playing = false
            audioError = NotesAudioFeedback.couldNotStartPlaybackMessage
        }
    }

    private func playFromTimestamp(_ note: VoiceNote, second: Int) {
        let clampedSecond = max(0, second)
        lastAudioTargetSecond = clampedSecond
        audioError = nil
        if audioFetchTask != nil { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
        if audioPlayer == nil {
            guard let url = store.audioURL(for: note) else {
                audioError = NotesAudioFeedback.unavailableMessage
                return
            }
            if SpaceSyncFlag.isOn, !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                fetchAndPlayAudio(note, targetSecond: clampedSecond)
                return
            }
            do {
                audioPlayer = try AVAudioPlayer(contentsOf: url)
            } catch {
                playing = false
                audioError = NotesAudioFeedback.playbackErrorMessage(for: error)
                return
            }
        }
        guard let audioPlayer else {
            audioError = NotesAudioFeedback.unavailableMessage
            return
        }
        startPlayback(audioPlayer, at: clampedSecond)
    }

    private func toggleAudio(_ note: VoiceNote) {
        if playing {
            audioPlayer?.pause()
            playing = false
            return
        }
        if audioFetchTask != nil { return }
        lastAudioTargetSecond = nil
        audioError = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
        if audioPlayer == nil {
            guard let url = store.audioURL(for: note) else {
                audioError = NotesAudioFeedback.unavailableMessage
                return
            }
            if SpaceSyncFlag.isOn, !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                fetchAndPlayAudio(note, targetSecond: nil)
                return
            }
            do {
                audioPlayer = try AVAudioPlayer(contentsOf: url)
            } catch {
                playing = false
                audioError = NotesAudioFeedback.playbackErrorMessage(for: error)
                return
            }
        }
        guard let audioPlayer else {
            audioError = NotesAudioFeedback.unavailableMessage
            return
        }
        startPlayback(audioPlayer, at: nil)
    }

    private func playFromContext(_ context: VoiceNote.Context) {
        guard let episodeID = context.episodeID else { return }
        for podcast in library.podcasts {
            guard let episode = podcast.episode(episodeID) else { continue }
            contextError = nil
            player.play(episode, in: podcast, autoSleepEligible: false)
            if let timestamp = context.timestamp { player.seek(to: timestamp) }
            return
        }
        let message = NotesErrorFeedback.missingEpisodeMessage
        contextError = message
        ToastCenter.shared.notify(message)
    }

    private func shareText(_ note: VoiceNote) -> String {
        var parts = [note.displayTitle]
        if let anchor = note.context?.anchorLine { parts.append(anchor) }
        if let excerpt = note.context?.transcriptExcerpt, !excerpt.isEmpty {
            parts.append("“\(excerpt)”")
        }
        return parts.joined(separator: "\n\n")
    }

    private func sourceIcon(_ note: VoiceNote) -> String {
        if note.displaysAsWrittenNote { return "square.and.pencil" }
        return switch note.source {
        case .watch: "applewatch"
        case .iPhone: "iphone"
        case .mac: "laptopcomputer"
        case nil: "waveform"
        }
    }
}

private struct VoiceNoteAudioScrubber: View {
    let audioPlayer: AVAudioPlayer
    @Binding var playing: Bool
    let seekRevision: Int

    @State private var audioPosition: TimeInterval
    @State private var ticker: AnyCancellable?

    init(audioPlayer: AVAudioPlayer, playing: Binding<Bool>, seekRevision: Int) {
        self.audioPlayer = audioPlayer
        self._playing = playing
        self.seekRevision = seekRevision
        _audioPosition = State(initialValue: audioPlayer.currentTime)
    }

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { min(audioPosition, audioPlayer.duration) },
                set: {
                    audioPosition = $0
                    audioPlayer.currentTime = $0
                }
            ), in: 0...audioPlayer.duration)
            .accessibilityLabel("Recording position")
            .accessibilityValue("\(VoiceNote.Context.clock(audioPosition)) of \(VoiceNote.Context.clock(audioPlayer.duration))")

            HStack {
                Text(VoiceNote.Context.clock(audioPosition))
                Spacer()
                Text(VoiceNote.Context.clock(audioPlayer.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 360)
        .onAppear {
            audioPosition = audioPlayer.currentTime
            if playing { startTicker() }
        }
        .onChange(of: playing) { _, isPlaying in
            if isPlaying { startTicker() } else { stopTicker() }
        }
        .onChange(of: seekRevision) { _, _ in
            audioPosition = audioPlayer.currentTime
        }
        .onDisappear {
            stopTicker()
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect().sink { _ in
            audioPosition = audioPlayer.currentTime
            if playing && !audioPlayer.isPlaying {
                playing = false
                audioPosition = audioPlayer.duration
            }
        }
    }

    private func stopTicker() {
        if audioPosition < audioPlayer.duration {
            audioPosition = audioPlayer.currentTime
        }
        ticker?.cancel()
        ticker = nil
    }
}
#endif
