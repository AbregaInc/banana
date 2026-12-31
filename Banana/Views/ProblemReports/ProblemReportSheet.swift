import SwiftUI

struct ProblemReportSheet: View {
    @State var draft: ProblemReportDraft
    let send: (ProblemReportDraft) -> Bool
    let cancel: () -> Void
    @FocusState private var noteFocused: Bool
    @State private var unsaved = false

    var body: some View {
        Group {
            #if os(macOS)
            macSheet
            #else
            iosSheet
            #endif
        }
        .alert("Report Not Saved", isPresented: $unsaved) {
            Button("Retry") {
                if !send(draft) {
                    Task { @MainActor in unsaved = true }
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Banana couldn\u{2019}t save your report on this device. Your note is still here so you can try again.")
        }
    }

    @ViewBuilder private var attachmentRows: some View {
        if let screenshot = draft.screenshot {
            Toggle(isOn: $draft.includeScreenshot) {
                HStack(spacing: DS.Space.s) {
                    thumbnail(screenshot)
                    Text("Screenshot")
                }
            }
            .accessibilityIdentifier("report.screenshot")
        }
        Label("Log", systemImage: "doc.text")
        if let context = draft.pageContext {
            switch context.row {
            case .toggle(let title, _):
                Toggle(isOn: $draft.includePage) { Label(title, systemImage: "envelope") }
                    .accessibilityIdentifier("report.page")
            case .fixed(let title):
                Label(title, systemImage: "info.circle")
            }
        }
    }

    #if !os(macOS)
    private var iosSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Problem description", text: $draft.note, prompt: Text("What happened?"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(3...8)
                        .focused($noteFocused)
                        .accessibilityIdentifier("report.note")
                }
                Section { attachmentRows }
            }
            .formStyle(.grouped)
            .navigationTitle("Report a Problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel(id: "report.cancel", cancel)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { unsaved = !send(draft) }
                        .sheetConfirm()
                        .accessibilityIdentifier("report.send")
                }
            }
        }
    }
    #endif

    #if os(macOS)
    private var macSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Report a Problem")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, DS.Space.l)
            .frame(height: 48)
            Divider()
            VStack(alignment: .leading, spacing: DS.Space.l) {
                ZStack(alignment: .topLeading) {
                    if draft.note.isEmpty {
                        Text("What happened?")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $draft.note)
                        .font(.system(size: 13))
                        .frame(minHeight: 96, maxHeight: 160)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .focused($noteFocused)
                        .accessibilityIdentifier("report.note")
                }
                .background(
                    Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                }

                VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                    Text("Included")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        if let screenshot = draft.screenshot {
                            HStack(spacing: DS.Space.m) {
                                thumbnail(screenshot)
                                Text("Screenshot")
                                    .font(.system(size: 13))
                                Spacer(minLength: DS.Space.s)
                                Toggle("Screenshot", isOn: $draft.includeScreenshot)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .tint(DS.Palette.accent)
                                    .accessibilityIdentifier("report.screenshot")
                            }
                            .padding(.horizontal, DS.Space.m)
                            .padding(.vertical, 8)
                            Divider().padding(.horizontal, DS.Space.m)
                        }
                        HStack(spacing: DS.Space.m) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text("Diagnostic log")
                                .font(.system(size: 13))
                            Spacer(minLength: DS.Space.s)
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, DS.Space.m)
                        .frame(minHeight: 34)
                        if let context = draft.pageContext {
                            Divider().padding(.horizontal, DS.Space.m)
                            switch context.row {
                            case .toggle(let title, _):
                                HStack(spacing: DS.Space.m) {
                                    Image(systemName: "envelope")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18)
                                    Text(title)
                                        .font(.system(size: 13))
                                    Spacer(minLength: DS.Space.s)
                                    Toggle(title, isOn: $draft.includePage)
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.mini)
                                        .tint(DS.Palette.accent)
                                        .accessibilityIdentifier("report.page")
                                }
                                .padding(.horizontal, DS.Space.m)
                                .frame(minHeight: 34)
                            case .fixed(let title):
                                HStack(spacing: DS.Space.m) {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18)
                                    Text(title)
                                        .font(.system(size: 13))
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, DS.Space.m)
                                .frame(minHeight: 34)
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
            .padding(DS.Space.l)
            MacSheetFooter {
                Button("Cancel", action: cancel)
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("report.cancel")
                Button("Send") { unsaved = !send(draft) }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("report.send")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            await Task.yield()
            noteFocused = true
        }
    }
    #endif

    @ViewBuilder private func thumbnail(_ image: PlatformImage) -> some View {
        #if os(iOS)
        Image(uiImage: image).resizable().scaledToFit()
            .frame(width: 28, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        #else
        Image(nsImage: image).resizable().scaledToFit()
            .frame(width: 56, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        #endif
    }
}
