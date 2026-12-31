import SwiftUI

struct AppIconChoices: View {
    @ObservedObject private var selection = AppIconSelection.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var direction
    #if os(macOS)
    @State private var hoveredGaze: BananaGaze?
    #endif

    private var iconSize: CGFloat {
        #if os(macOS)
        68
        #else
        48
        #endif
    }

    var body: some View {
        Section {
            if typeSize.isAccessibilitySize {
                ForEach(BananaGaze.allCases, id: \.self) { gaze in
                    choice(gaze)
                }
            } else {
                #if os(macOS)
                let columns = Array(repeating: GridItem(.flexible(), spacing: DS.Space.l), count: 3)
                LazyVGrid(columns: columns, spacing: DS.Space.l) {
                    ForEach(BananaGaze.pickerRows(in: direction).flatMap { $0 }, id: \.self) { gaze in
                        choice(gaze)
                    }
                }
                .padding(.vertical, DS.Space.m)
                .padding(.horizontal, DS.Space.s)
                #else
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
                #endif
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
        let isSelected = selection.selected == gaze
        let isPending = selection.pending == gaze
        return Button {
            Task { await selection.choose(gaze) }
        } label: {
            let face = BananaIconTile(image: Image(gaze.choiceImageName), size: iconSize)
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
                #if os(macOS)
                let ringRadius = iconSize * 0.22 + 5
                VStack(spacing: DS.Space.s) {
                    ZStack {
                        face
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                            .opacity(isPending ? 0.55 : 1)
                        if isPending {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(4)
                    .background {
                        if hoveredGaze == gaze && !isSelected {
                            RoundedRectangle(cornerRadius: ringRadius, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                        }
                    }
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: ringRadius, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2.5)
                        }
                    }
                    Text(gaze.title)
                        .font(.callout)
                        .fontWeight(isSelected ? .medium : .regular)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Space.xs)
                .contentShape(Rectangle())
                #else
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
                #endif
            }
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering in
            hoveredGaze = hovering ? gaze : (hoveredGaze == gaze ? nil : hoveredGaze)
        }
        #endif
        .disabled(selection.pending != nil)
        .accessibilityLabel(gaze.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
