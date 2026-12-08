#if !BANANA_PUBLIC
import SwiftUI

struct MailFaceView: View {
    let face: MailFace
    let size: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var picture: CGImage?
    @State private var shownFor = ""
    @State private var permissionGeneration: UInt64 = 0

    private var px: Int { Int((size * scale).rounded(.up)) }

    var body: some View {
        let ready = (shownFor == face.address ? picture : nil)
            ?? (face.address.isEmpty ? nil : MailSenderImages.cached(face.address, px: px))
        Monogram(initial: face.initial, hue: face.hue, size: size)
            .overlay {
                if let ready {
                    Image(decorative: ready, scale: scale)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .background(Color.white)
                        .clipShape(Circle())
                        .transition(.opacity)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: MailSenderImages.permissionsChanged)) { _ in
                permissionGeneration &+= 1
            }
            .task(id: TaskKey(address: face.address, px: px, generation: permissionGeneration)) {
                guard !face.address.isEmpty else { return }
                if permissionGeneration == 0, MailSenderImages.cached(face.address, px: px) != nil { return }
                let address = face.address
                let got = await MailSenderImages.shared.image(for: address, px: px)
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.2)) {
                    shownFor = address
                    picture = got
                }
            }
    }

    private struct TaskKey: Equatable { var address: String; var px: Int; var generation: UInt64 }
}

#endif
