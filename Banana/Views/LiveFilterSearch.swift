import SwiftUI

struct LiveFilterSearch: View {
    let scope: String
    var sources: [LiveFilterParser.Source] = []
    @Binding var filter: LiveFilter
    var typed: String? = nil
    var outside: Binding<String>? = nil
    var insets = EdgeInsets()
    @State private var ownSentence = ""
    @State private var typing = false
    @State private var editing: LiveFilter.Term?
    @State private var editorIndex = 0
    @State private var editorDraft = ""
    @State private var manualEdit = false

    private struct ParseKey: Hashable { var sentence: String; var sources: [LiveFilterParser.Source] }
    private let dateChoices = ["today", "yesterday", "tomorrow", "thisWeek", "nextWeek", "lastWeek", "thisMonth", "lastMonth", "7days", "30days"]
    private var sentence: String {
        get { outside?.wrappedValue ?? ownSentence }
        nonmutating set { if let outside { outside.wrappedValue = newValue } else { ownSentence = newValue } }
    }

    static func showsAnything(_ filter: LiveFilter, sentence: String) -> Bool {
        !chips(filter, sentence: sentence).isEmpty || !filter.issues.isEmpty
    }

    private static func chips(_ filter: LiveFilter, sentence: String) -> [LiveFilter.Term] {
        filter.terms.filter { $0.field != "text" || sentence.isEmpty }
    }

    var body: some View {
        Group {
            if outside != nil && !Self.showsAnything(filter, sentence: sentence) {
                Color.clear.frame(height: 0)
            } else {
                content.padding(insets)
            }
        }
        .onChange(of: sentence) { _, _ in if !manualEdit { typing = true } }
        .onAppear {
            if let typed, sentence.isEmpty { sentence = typed } else { showOutsideText() }
        }
        .onChange(of: filter) { _, _ in showOutsideText() }
        .task(id: ParseKey(sentence: sentence, sources: sources)) {
            if manualEdit { manualEdit = false; typing = false; return }
            guard typing || !sentence.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled else { return }
            let input = sentence, module = scope, catalog = sources
            let parser = Task.detached(priority: .userInitiated) {
                LiveFilterParser.parse(input, scope: module, sources: catalog)
            }
            var next = await withTaskCancellationHandler { await parser.value } onCancel: { parser.cancel() }
            guard !Task.isCancelled else { return }
            next.firstWeekday = Calendar.app.firstWeekday
            filter = next
            typing = false
        }
        .sheet(item: $editing) { term in editor(term) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if outside == nil { field }
            if !chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { term in
                            HStack(spacing: 0) {
                                Button {
                                    editorIndex = filter.terms.firstIndex(where: { $0.id == term.id }) ?? 0
                                    editorDraft = term.value
                                    editing = term
                                } label: {
                                    Text(term.title)
                                        .padding(.leading, 10)
                                        .padding(.vertical, 9)
                                        #if os(iOS)
                                        .frame(minHeight: DS.Row.minHeight)
                                        #endif
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Edit \(term.title)")
                                Button { replace(term, with: nil) } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption)
                                        .padding(10)
                                        #if os(iOS)
                                        .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                                        #endif
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Remove \(term.title)")
                            }.buttonStyle(.plain).foregroundStyle(.tint)
                                .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.disabled(typing)
            }
            ForEach(filter.issues, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var field: some View {
        let placeholder = scope == "mail" ? "Search mail" : "Filter results"
        return HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            #if os(macOS)
            ZStack(alignment: .leading) {
                if ownSentence.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary.opacity(0.78))
                        .allowsHitTesting(false)
                }
                TextField("", text: $ownSentence)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .accessibilityLabel(placeholder)
                    .accessibilityIdentifier(scope == "mail" ? "mail.search.query" : "filters.\(scope).query")
            }
            #else
            TextField(placeholder, text: $ownSentence)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(scope == "mail" ? "mail.search.query" : "filters.\(scope).query")
            #endif
            if !sentence.isEmpty || !filter.isEmpty {
                Button { manualEdit = !sentence.isEmpty; sentence = ""; filter = LiveFilter(scope: scope) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.secondary.opacity(0.65))
                }
                .iconButton()
                .accessibilityLabel(scope == "mail" ? "Clear mail search" : "Clear filters")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func editor(_ term: LiveFilter.Term) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader("Edit Filter")
            editorForm(term)
                .editingFormStyle()
            MacSheetFooter {
                Button("Done") { editing = nil }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("sheet.close")
            }
        }
        .frame(width: 380, height: 340)
        #else
        NavigationStack {
            editorForm(term)
                .navigationTitle("Edit filter")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetClose { editing = nil } }
        }
        .presentationDetents([.medium, .large])
        #endif
    }

    private func editorForm(_ term: LiveFilter.Term) -> some View {
        Form {
            if term.field == "date" {
                ForEach(dateChoices, id: \.self) { value in choice(term, value: value) }
            } else if term.field == "calendar" {
                ForEach(sources, id: \.self) { source in choice(term, value: source.id, label: source.name) }
            } else if ["archived", "unread", "starred", "important", "allDay"].contains(term.field) {
                choice(term, value: "true"); choice(term, value: "false")
            } else if term.field == "status" {
                ForEach(term.op == "not" ? ["accepted", "tentative", "declined", "canceled"] : ["accepted", "tentative", "declined"], id: \.self) { choice(term, value: $0) }
            } else if term.field == "kind", scope == "workouts" {
                ForEach(["strength", "running", "walking", "cycling", "swimming", "yoga"], id: \.self) { choice(term, value: $0) }
            } else {
                TextField(term.field == "duration" ? "Minutes" : "Contains", text: $editorDraft)
                    .onChange(of: editorDraft) { _, value in
                        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty, filter.terms.indices.contains(editorIndex) else { return }
                        var changed = filter.terms[editorIndex]
                        changed.value = clean
                        changed.label = nil
                        replace(filter.terms[editorIndex], with: changed, close: false)
                    }
                    .onSubmit {
                        let clean = editorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if clean.isEmpty, filter.terms.indices.contains(editorIndex) {
                            replace(filter.terms[editorIndex], with: nil, close: true)
                        } else {
                            editing = nil
                        }
                    }
            }
        }
    }

    private var chips: [LiveFilter.Term] { Self.chips(filter, sentence: sentence) }

    private func showOutsideText() {
        guard sentence.isEmpty, !filter.terms.isEmpty, filter.terms.allSatisfy({ $0.field == "text" }) else { return }
        manualEdit = true
        sentence = filter.text
    }

    private func choice(_ term: LiveFilter.Term, value: String, label: String? = nil) -> some View {
        var changed = term
        changed.value = value; changed.label = label
        return Button { replace(term, with: changed) } label: {
            HStack { Text(changed.title).foregroundStyle(.primary); Spacer(); if term.value == value { Image(systemName: "checkmark") } }
        }
    }
    private func replace(_ term: LiveFilter.Term, with replacement: LiveFilter.Term?, close: Bool = true) {
        manualEdit = !sentence.isEmpty; sentence = ""; typing = false
        if let index = filter.terms.firstIndex(where: { $0.id == term.id }) {
            if let replacement { filter.terms[index] = replacement } else { filter.terms.remove(at: index) }
        }
        if close { editing = nil }
    }
}

struct PageFilterSearch: View {
    let scope: String
    @Binding var filter: LiveFilter
    var insets = EdgeInsets()
    var leaveDetail: (() -> Void)? = nil
    @Environment(\.bottomBarShell) private var bottomBarShell
    @ObservedObject private var query = ShellSearch.shared.pageQuery

    var body: some View {
        if bottomBarShell {
            LiveFilterSearch(scope: scope, filter: $filter,
                             outside: Binding(get: { query.words[scope] }, set: { ShellSearch.shared.setWords($0, for: scope) }),
                             insets: insets)
                .onChange(of: query.words[scope].isEmpty) { _, empty in if !empty { leaveDetail?() } }
        } else {
            LiveFilterSearch(scope: scope, filter: $filter, insets: insets)
        }
    }
}
