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
                Button("Send") { unsaved = !send(draft) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("report.send")
            }
        }
        .padding(DS.Space.xl)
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
