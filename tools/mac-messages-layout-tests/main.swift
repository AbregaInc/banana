import AppKit
import SwiftUI
import Vision

struct Fixture: View {
    let messages: [WhatsAppText]
    let selected: Bool

    var body: some View {
        MacMessagesSplit {
            List(0..<50, id: \.self) { index in
                let mail = index.isMultiple(of: 2)
                MacConversationRow(title: mail ? "Noor Haddad" : "Design group", subject: mail ? "Website review" : nil,
                                   preview: mail ? "The updated screens are ready." : "Noor reacted 👍",
                                   date: .now, unread: index < 3, isEmail: mail)
            }
        } reader: {
            if selected {
                VStack(alignment: .leading) {
                    Text("Design group").font(.headline)
                    Divider()
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(messages) { message in
                                MacMessageBubble(message: message, sender: message.FromMe ? "You" : "Noor Haddad",
                                    reactions: message.FromMe ? [:] : ["me": "👍", "member": "👍"], canReact: true) { _ in }
                            }
                        }
                    }
                    Divider()
                    TextField("Message via WhatsApp", text: .constant(""))
                }.padding()
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }
}

@main struct Check {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let texts = ["The updated screens are ready.", "Thanks, I’ll review them today."]
        let rows = texts.enumerated().map { index, text in
            ["ChatJID": "123@g.us", "SenderJID": "456@lid", "MsgID": String(index), "SenderName": "Noor Haddad",
             "FromMe": index == 1, "Text": text, "DisplayText": text, "MediaType": "", "Revoked": false, "DeletedForMe": false] as [String: Any]
        }
        let messages = try JSONDecoder().decode([WhatsAppText].self, from: JSONSerialization.data(withJSONObject: rows))
        for (width, height, selected) in [(918, 728, false), (918, 728, true), (640, 480, true)] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: height)
            let host = NSHostingView(rootView: Fixture(messages: messages, selected: selected))
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            host.layoutSubtreeIfNeeded()
            func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
            let views = descendants(host)
            let scrolls = views.compactMap { $0 as? NSScrollView }
            guard let list = scrolls.first, list.bounds.height >= CGFloat(height) - 2 else {
                fatalError("Conversation list collapsed at \(width) × \(height): \(scrolls.map { $0.bounds.size })")
            }
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if selected, let image = bitmap.cgImage {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                let lines = request.results ?? []
                let edge = list.bounds.width / CGFloat(width)
                func position(_ fragment: String) -> CGRect? {
                    lines.first { $0.boundingBox.midX > edge && ($0.topCandidates(1).first?.string.localizedCaseInsensitiveContains(fragment) ?? false) }?.boundingBox
                }
                guard let incoming = position("screens are ready"), let outgoing = position("review them today"),
                      incoming.minX < outgoing.minX, incoming.maxX < outgoing.maxX else {
                    fatalError("Incoming and outgoing text must be readable on their respective sides")
                }
            }
            if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
                let file = URL(filePath: path).appending(path: "inbox-\(width)-\(selected ? "chat" : "empty").png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
            print("Viewport \(width) × \(height), list \(list.bounds.size), selected \(selected)")
        }
    }
}
