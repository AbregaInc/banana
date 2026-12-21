import SwiftUI

struct FreeBadge: View {
    var body: some View {
        Text("Free")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background {
                Capsule().strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
            }
            .accessibilityLabel("Shown as free")
    }
}

extension View {
    @ViewBuilder
    func freeBlockTreatment(_ isFree: Bool, tint: Color, cornerRadius: CGFloat = 4) -> some View {
        overlay {
            if isFree {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        tint.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
            }
        }
    }
}
