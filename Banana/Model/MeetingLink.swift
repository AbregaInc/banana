import SwiftUI

extension MapsProvider {
    func directionsURL(for meeting: MeetingInfo) -> URL? {
        let dest: String
        if let c = meeting.coordinate { dest = "\(c.latitude),\(c.longitude)" }
        else if let a = meeting.address, !a.isEmpty { dest = a }
        else { return nil }
        let enc = dest.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? dest
        switch self {
        case .apple:  return URL(string: "http://maps.apple.com/?daddr=\(enc)&dirflg=d")
        case .google: return URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(enc)")
        }
    }
}

struct DirectionsButton: View {
    let meeting: MeetingInfo
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openURL) private var openURL
    @State private var asking = false

    var body: some View {
        Button {
            if let p = settings.mapsProvider { open(p) } else { asking = true }
        } label: {
            Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.secondarySmall)
        .fixedSize()
        .confirmationDialog("Open directions in", isPresented: $asking, titleVisibility: .visible) {
            Button("Apple Maps") { settings.mapsProvider = .apple; open(.apple) }
            Button("Google Maps") { settings.mapsProvider = .google; open(.google) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pick your maps app. You can change this later in Settings.")
        }
    }

    private func open(_ p: MapsProvider) { if let url = p.directionsURL(for: meeting) { openURL(url) } }
}
