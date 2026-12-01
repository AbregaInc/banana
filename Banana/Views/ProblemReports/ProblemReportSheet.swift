import SwiftUI

/// Report a problem: one optional field, what goes with it, and Send. System controls only.
struct ProblemReportSheet: View {
    @State var draft: ProblemReportDraft
    let send: (ProblemReportDraft) -> Void
    let cancel: () -> Void
    @FocusState private var noteFocused: Bool

    var body: some View {
        #if os(macOS)
        macSheet
        #else
        iosSheet
        #endif
    }

    /// What goes with the note, and what the person can switch off. The same rows on every platform.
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
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .accessibilityIdentifier("report.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { send(draft) }
                        .sheetConfirm()
                        .accessibilityIdentifier("report.send")
                }
            }
        }
    }
    #endif

    #if os(macOS)
    /// A Mac sheet is a window of its own, so it carries its own title and buttons instead of a
    /// navigation bar and toolbar (a hand-built window sheet shows neither): a field that is plainly
    /// a field and has the caret when it opens, the rows, and Cancel and Send at the bottom. It sizes
    /// itself to its content, so nothing is cut off.
    private var macSheet: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            Text("Report a Problem").font(.headline)
            TextField("Problem description", text: $draft.note, prompt: Text("What happened?"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .lineLimit(4...8)
                .focused($noteFocused)
                .accessibilityIdentifier("report.note")
            VStack(alignment: .leading, spacing: DS.Space.m) { attachmentRows }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("report.cancel")
                Button("Send") { send(draft) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("report.send")
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            await Task.yield()   // the window is up before the caret goes in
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
