import SwiftUI

struct AppIconChoices: View {
    @ObservedObject private var selection = AppIconSelection.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Section {
            if typeSize.isAccessibilitySize {
                ForEach(BananaGaze.allCases, id: \.self) { gaze in
                    choice(gaze)
                }
            } else {
                VStack(spacing: DS.Space.m) {
                    ForEach(BananaGaze.pickerRows(in: direction), id: \.self) { row in
                        HStack(alignment: .top, spacing: DS.Space.xs) {
                            ForEach(row, id: \.self) { gaze in choice(gaze) }
                        }
                    }
                }
                .padding(.vertical, DS.Space.s)
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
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

    private func choice(_ gaze: BananaGaze) -> some View {
        Button {
            Task { await selection.choose(gaze) }
        } label: {
            let face = BananaIconTile(image: Image(gaze.choiceImageName), size: 48)
            if typeSize.isAccessibilitySize {
                HStack(spacing: DS.Space.m) {
                    face
                    Text(gaze.title)
                    Spacer()
                    indicator(for: gaze)
                }
                .padding(.vertical, DS.Space.xs)
                .contentShape(Rectangle())
            } else {
                VStack(spacing: DS.Space.s) {
                    face.overlay(alignment: .bottomTrailing) {
                        indicator(for: gaze)
                            .padding(-DS.Space.xs)
                    }
                    Text(gaze.title)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Space.xs)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(selection.pending != nil)
        .accessibilityLabel(gaze.title)
        .accessibilityAddTraits(selection.selected == gaze ? .isSelected : [])
        .accessibilityIdentifier("settings.icon.\(gaze.rawValue)")
    }

    @ViewBuilder private func indicator(for gaze: BananaGaze) -> some View {
        if selection.pending == gaze {
            ProgressView()
                .controlSize(.small)
                .frame(width: 20, height: 20)
                .background(.background, in: Circle())
        } else if selection.selected == gaze {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18, weight: .bold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, DS.Palette.accent)
                .padding(1)
                .background(.background, in: Circle())
                .accessibilityHidden(true)
        }
    }
}
