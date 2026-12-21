import SwiftUI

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
