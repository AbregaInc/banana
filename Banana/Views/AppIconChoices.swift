import SwiftUI

struct AppIconChoices: View {
    @ObservedObject private var selection = AppIconSelection.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            ForEach(BananaGaze.allCases, id: \.self) { gaze in
                Button {
                    Task { await selection.choose(gaze) }
                } label: {
                    HStack(spacing: DS.Space.m) {
                        Image(gaze.choiceImageName)
                            .renderingMode(.original)
                            .resizable()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)
                        Text(gaze.title)
                        Spacer()
                        if selection.pending == gaze {
                            ProgressView().controlSize(.small)
                        } else if selection.selected == gaze {
                            Image(systemName: "checkmark")
                                .foregroundStyle(DS.Palette.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, DS.Space.xs)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(selection.pending != nil)
                .accessibilityLabel(gaze.title)
                .accessibilityAddTraits(selection.selected == gaze ? .isSelected : [])
                .accessibilityIdentifier("settings.icon.\(gaze.rawValue)")
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { selection.refresh() }
        }
        .alert("Couldn’t change icon", isPresented: Binding(
            get: { selection.errorMessage != nil },
            set: { if !$0 { selection.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(selection.errorMessage ?? "")
        }
    }
}
