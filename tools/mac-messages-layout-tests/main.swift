import AppKit
import AVFoundation
import Contacts
import SwiftUI
import Vision

extension View {
    func iconButton() -> some View { buttonStyle(.plain) }
}

extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
    static var secondary: BorderedButtonStyle { .bordered }
    static var secondarySmall: BorderedButtonStyle { .bordered }
}

extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
    static var primary: BorderedProminentButtonStyle { .borderedProminent }
}

@MainActor final class Selection: ObservableObject {
    @Published var selected = false
    @Published var wideContent = false
}

struct Fixture: View {
    let messages: [WhatsAppText]
    @ObservedObject var selection: Selection

    var body: some View {
        MacMessagesSplit {
            List(0..<50, id: \.self) { index in
                let mail = index.isMultiple(of: 2)
                MacConversationRow(title: mail ? "Noor Haddad" : "Design group", subject: mail ? "Website review" : nil,
                                   preview: mail ? "The updated screens are ready." : "Noor reacted 👍",
                                   date: .now, unread: index < 3) {
                    if mail { Text("N").frame(width: 20, height: 20).background(.blue, in: Circle()) }
                    else { Image(systemName: "person.2.circle.fill") }
                }
            }
        } reader: {
            if selection.wideContent {
                Text(String(repeating: "Wide content ", count: 30)).fixedSize()
            } else if selection.selected {
                VStack(alignment: .leading) {
                    Text("Design group").font(.headline)
                    Divider()
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(messages) { message in
                                MacMessageBubble(message: message, sender: message.FromMe ? "You" : "Noor Haddad",
                                    senderReference: EntityReference.whatsAppParticipant(message.FromMe ? "123@s.whatsapp.net" : "456@lid",
                                                                                           name: message.FromMe ? "You" : "Noor Haddad"),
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
    @MainActor static func main() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data(base64Encoded: "UklGRoQAAABXRUJQVlA4WAoAAAACAAAADwAADwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAA8AAA8AAHgAAAJWUDhMDwAAAC8PwAMABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAA8AAA8AAPAAAABWUDhMDwAAAC8PwAMABxDR//4HIqL/AQA=")!
        try data.write(to: url)
        let frames = try WhatsAppStickerFrames(url: url)
        precondition(frames.count == 2)
        let (first, delay) = try await frames.frame(0)
        let (second, _) = try await frames.frame(1)
        precondition(abs(delay - 0.12) < 0.005)
        precondition((first.dataProvider?.data as Data?) != (second.dataProvider?.data as Data?))
        let photoURL = url.appendingPathExtension("jpg")
        defer { try? FileManager.default.removeItem(at: photoURL) }
        let photo = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 720, bitsPerSample: 8,
                                     samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try photo.representation(using: .jpeg, properties: [:])!.write(to: photoURL)
        let thumbnail = try MacWhatsAppPhoto.thumbnail(at: photoURL)
        precondition(thumbnail.width == 720 && thumbnail.height == 360)
        let urlText = "https://example.org/story?a=one_two&b=46"
        let digest = "_Digest_\n\n- A *bold* update at " + urlText + "\n- `_literal_`"
        let rich = MacWhatsAppText.formatted(digest)
        precondition(String(rich.characters) == "Digest\n\n• A bold update at " + urlText + "\n• _literal_")
        precondition(rich.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        precondition(rich.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        precondition(rich.runs.contains { $0.link?.absoluteString == urlText })
        precondition(MacWhatsAppText.formatted(urlText).runs.first?.link?.absoluteString == urlText)
        let person = WhatsAppMention(range: NSRange(location: 3, length: 12), jid: "123@s.whatsapp.net", name: "Noor Haddad")
        let mention = MacWhatsAppText.formatted("Hi @Noor Haddad.", mentions: [person])
        let destination = mention.runs.compactMap(\.link).first!
        precondition(MacWhatsAppText.contact(for: destination, mentions: [person]) == person)
        precondition(MacWhatsAppText.contact(for: URL(string: "banana-mention://contact/1")!, mentions: [person]) == nil)
        let highlighted = mention.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        precondition(highlighted.count == 1 && String(mention[highlighted[0].range].characters) == "@Noor Haddad")
        let other = WhatsAppMention(range: NSRange(location: 18, length: 12), jid: "999@lid", name: person.name)
        let repeated = MacWhatsAppText.formatted("Hi @Noor Haddad / @Noor Haddad", mentions: [person, other])
        precondition(repeated.runs.compactMap(\.link).compactMap { MacWhatsAppText.contact(for: $0, mentions: [person, other]) } == [person, other])
        let address = EntityEndpoint.email("noor@plan.example")
        let number = EntityEndpoint.phone("+1 (555) 010-0123")
        let record = ContactEntity(id: "one", kind: .person, name: person.name, organization: "Plan",
                                   methods: [.init(endpoint: address, label: "Work"), .init(endpoint: number, label: "Mobile")], thumbnail: nil)
        let otherRecord = ContactEntity(id: "two", kind: .organization, name: "Plan", organization: "Plan",
                                        methods: [.init(endpoint: number, label: "Work")], thumbnail: nil)
        precondition(ContactEntity.unique([record, otherRecord], matching: .email("NOOR@plan.example")) == record)
        precondition(ContactEntity.unique([record, otherRecord], matching: .phone("+15550100123")) == nil)
        precondition(!record.matches(.phone("5550100123")) && EntityEndpoint.normalizedPhone("+1+23") == nil)
        let guest = EntityReference.guest(email: address.value, name: nil, organizer: false, response: "tentative")
        let mentioned = EntityReference(endpoint: .whatsApp(person.jid), name: person.name, context: "WhatsApp", phone: number.value)
        precondition(EntityReference.whatsAppParticipant("123@lid", name: person.name)?.phone == nil)
        precondition(EntityReference.whatsAppParticipant("123@s.whatsapp.net", name: person.name)?.phone == "+123")
        precondition(EntityReference.whatsAppParticipant("123@g.us", name: person.name) == nil)
        let group = EntityReference.whatsAppChat("123@g.us",name: "Design group")!
        let groupProfile = EntityProfile(reference: group, contact: nil)
        precondition(!group.allowsMatching && groupProfile.kind == .group && groupProfile.portraitJID == "123@g.us")
        checkParticipantActions(person: person, saved: record, group: groupProfile)
        let profiles = [guest, mentioned].map { EntityProfile(reference: $0, contact: record) }
        precondition(profiles[1].portraitJID == person.jid)
        precondition(profiles[0].portraitJID == EntityEndpoint.normalizedPhone(number.value).map { String($0.dropFirst()) + "@s.whatsapp.net" })
        precondition(EntityProfile(reference: guest, contact: nil).portraitJID == nil)
        precondition(profiles[0].id == profiles[1].id && profiles.allSatisfy { $0.methods.count == 2 })
        precondition(guest.context == "Guest · Tentative" && mentioned.lookup == number)
        precondition(EntityProfile(reference: guest, contact: nil).id != EntityProfile(reference: mentioned, contact: nil).id)
        precondition(EntityProfile(reference: guest, contact: otherRecord).kind == .organization)
        precondition(EntityContacts.preference(address) == EntityContacts.preference(.email("NOOR@plan.example")))
        var unverified = guest
        unverified.allowsMatching = false
        let unresolved = await EntityContacts.resolve(unverified, override: record.id)
        precondition(unresolved == nil)
        for unread in [false, true] {
            let controls = MessagesFocusControl(enabled: unread, modified: unread, toggle: {}) { EmptyView() }
            let host = NSHostingView(rootView: controls.frame(width: 190).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: unread ? .darkAqua : .aqua)
            window.contentView = host
            window.layoutIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            precondition(text.contains("Focus") && (!unread || text.contains("Modified")), text)
            if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: "inbox-filter-" + String(unread) + ".png"))
            }
        }
        try checkLayout()
        try await checkScrollPinning()
        try await checkPendingBubbles()
        try await checkCard()
        try checkPoll()
        try await checkMedia()
        try await checkPhotoReconnect()
        try await checkWhatsAppComposer()
    }

    @MainActor final class PhotoDirectory: MacWhatsAppChatDirectory {
        var requests = 0
        var requestedFullSize = false
        func profilePhoto(for jid: String, full: Bool) async -> CGImage? {
            requests += 1
            requestedFullSize = full
            let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0,y: 0,width: 4,height: 4))
            return context.makeImage()
        }
        func openDirectChat(for jid: String) -> (() -> Void)? { nil }
    }

    @MainActor static func checkPhotoReconnect() async throws {
        let directory = PhotoDirectory()
        func portrait(_ session: String?, full: Bool = false) -> some View {
            EntityNameButton(reference: .whatsAppParticipant("123@lid", name: "Noor")!) {
                WhatsAppProfilePhoto(jid: "123@lid", full: full, thumbnailSize: 20) { Color.clear.frame(width: 0, height: 1) }
                    .foregroundStyle(.secondary)
            }.frame(width: 32,height: 32).environment(\.whatsAppDirectory,directory).environment(\.whatsAppPhotoSession,session)
        }
        let host = NSHostingView(rootView: portrait(nil))
        let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 32,height: 32), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        precondition(directory.requests == 0)
        host.rootView = portrait("linked")
        host.layoutSubtreeIfNeeded()
        for _ in 0..<80 where directory.requests == 0 { try await Task.sleep(for: .milliseconds(25)) }
        try await Task.sleep(for: .milliseconds(60))
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds,to: bitmap)
        let color = bitmap.colorAt(x: bitmap.pixelsWide / 2,y: bitmap.pixelsHigh / 2)!.usingColorSpace(.deviceRGB)!
        precondition(directory.requests == 1 && color.greenComponent > max(color.redComponent, color.blueComponent) + 0.35, "Portrait requests \(directory.requests), color \(color)")
        host.rootView = portrait("linked",full: true)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<80 where !directory.requestedFullSize { try await Task.sleep(for: .milliseconds(25)) }
        precondition(directory.requestedFullSize)
        let group = EntityReference.whatsAppChat("123@g.us", name: "Design group")!
        let card = NSHostingView(rootView: EntityCard(reference: group)
            .environment(\.whatsAppDirectory, directory)
            .environment(\.whatsAppPhotoSession, "linked")
            .background(Color(nsColor: .windowBackgroundColor)))
        let cardWindow = NSWindow(contentRect: CGRect(origin: .zero, size: card.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        cardWindow.contentView = card
        cardWindow.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let snapshot = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
        card.cacheDisplay(in: card.bounds, to: snapshot)
        var portraitPixels = 0
        for x in stride(from: 0, to: snapshot.pixelsWide / 3, by: 4) {
            for y in stride(from: 0, to: snapshot.pixelsHigh, by: 4) {
                if let pixel = snapshot.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   pixel.greenComponent > max(pixel.redComponent, pixel.blueComponent) + 0.35 {
                    portraitPixels += 1
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
            try snapshot.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: "group-portrait-card.png"))
        }
        precondition(portraitPixels > 30, "Portrait samples \(portraitPixels), requests \(directory.requests)")
    }

    @MainActor static func checkPoll() throws {
        let short = NSHostingView(rootView: MacPollUpdateNotice(description: "When?") {}.frame(width: 160))
        let long = NSHostingView(rootView: MacPollUpdateNotice(description: String(repeating: "Which day works for you? ", count: 10)) {}.frame(width: 160))
        precondition(short.fittingSize.height == long.fittingSize.height && long.fittingSize.height <= 34)

        let data = Data(#"{"question":"Which day works?","options":["Tuesday","Friday"],"limit":1,"ballots":{"1@lid":["Friday"]},"incomplete":false}"#.utf8)
        let poll = try JSONDecoder().decode(WhatsAppPoll.self,from:data)
        for (width, appearance) in [(220,NSAppearance.Name.darkAqua),(300,.aqua)] {
            let host = NSHostingView(rootView: MacPollView(poll: poll,mine: [],online: true,ballotKey: "fixture.vote") { _ in }.padding(10)
                .frame(width: CGFloat(width)).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: CGRect(origin: .zero,size: host.fittingSize),styleMask: .borderless,backing: .buffered,defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.layoutIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds,to: bitmap)
            let hasEmeraldBar = (0..<bitmap.pixelsHigh).contains { y in
                stride(from: bitmap.pixelsWide / 4, to: bitmap.pixelsWide * 3 / 4, by: 4).allSatisfy { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return color.greenComponent > 0.4 && color.greenComponent > color.redComponent + 0.25 &&
                        color.greenComponent > color.blueComponent + 0.06
                }
            }
            precondition(hasEmeraldBar, "An option with votes should show an emerald bar even when unselected")
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            precondition(([poll.question] + poll.options).allSatisfy { lines.contains($0) })
            if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
                try bitmap.representation(using:.png,properties:[:])!.write(to: URL(filePath:path).appending(path:"poll-\(width).png"))
            }
        }
    }

    @MainActor static func checkMedia() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "sample.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        samples.frameLength = samples.frameCapacity
        samples.floatChannelData![0].initialize(repeating: 0, count: Int(samples.frameLength))
        try AVAudioFile(forWriting: input, settings: format.settings).write(from: samples)
        let opus = try await WhatsAppAudio.voiceFile(from: input)
        defer { try? FileManager.default.removeItem(at: opus) }
        let opusFile = try Data(contentsOf: opus)
        precondition(opusFile.starts(with: Data("OggS".utf8)))
        let source = try await WhatsAppAudio.playableURL(opus,audio: true)
        defer { if source != opus { try? FileManager.default.removeItem(at: source) } }
        let playable = try await AVURLAsset(url: source).load(.isPlayable)
        precondition(playable)
        for scheme in [ColorScheme.light, .dark] {
            let first = WhatsAppTheme.senderColor(for: "456@lid", scheme: scheme)
            precondition(first == WhatsAppTheme.senderColor(for: "456@lid", scheme: scheme))
            let colors = (1...32).map { WhatsAppTheme.senderColor(for: "\($0)@lid", scheme: scheme) }
            precondition(colors.contains { $0 != first })
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_004_000)
        precondition(WhatsAppTheme.relativeDayLabel(for: now, now: now, calendar: calendar) == "Today")
        precondition(WhatsAppTheme.relativeDayLabel(for: now.addingTimeInterval(-86_400), now: now, calendar: calendar) == "Yesterday")
        precondition(!WhatsAppTheme.relativeDayLabel(for: now.addingTimeInterval(-172_800), now: now, calendar: calendar).isEmpty)
        let deliveryCases: [(Bool, Bool, Int, Int, WhatsAppDeliveryVisual)] = [
            (false, false, 1, 1, .none), (true, true, 1, 1, .none),
            (true, false, 0, 0, .sent), (true, false, 1, 0, .delivered), (true, false, 1, 1, .read)
        ]
        for (outgoing, revoked, delivered, read, expected) in deliveryCases {
            let row: [String: Any] = ["ChatJID": "1@g.us", "MsgID": "delivery", "SenderName": "", "SenderJID": "2@lid",
                                      "FromMe": outgoing, "Text": "Ready", "DisplayText": "Ready", "MediaType": "",
                                      "DeliveredTo": delivered, "ReadBy": read, "Revoked": revoked, "DeletedForMe": false]
            let message = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row))
            precondition(WhatsAppDeliveryVisual(message: message) == expected)
        }
        for (width, appearance) in [(240,NSAppearance.Name.darkAqua),(330,.aqua)] {
            let row: [String: Any] = ["ChatJID":"1@g.us","MsgID":"sample","SenderName":"Noor","SenderJID":"2@lid",
                "FromMe":true,"Text":"","DisplayText":"","MediaType":"document","Filename":"Agenda.pdf","Edited":true,
                "ReadBy":2,"Revoked":false,"DeletedForMe":false]
            let message = try JSONDecoder().decode(WhatsAppText.self,from: JSONSerialization.data(withJSONObject: row))
            let host = NSHostingView(rootView: MacMessageBubble(message: message,sender: "You",reactions: [:],canReact: false,
                loadMedia: { _ in input }) { _ in }.padding().frame(width: CGFloat(width)).background(Color(nsColor:.windowBackgroundColor)))
            let window = NSWindow(contentRect: CGRect(origin: .zero,size: host.fittingSize),styleMask: .borderless,backing: .buffered,defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.layoutIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds,to: bitmap)
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            precondition(text.contains("Agenda.pdf") && text.contains("Edite"), text)
            let delivery = WhatsAppDeliveryVisual(message: message)
            precondition(delivery == .read)
            let meta = WhatsAppBubbleMeta(timestamp: nil, edited: true, delivery: delivery, receiptSpoken: message.receiptLabel, fromMe: true)
            precondition(meta.spokenLabel == "Edited, Read by 2")
            if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
                try bitmap.representation(using:.png,properties:[:])!.write(to: URL(filePath:path).appending(path:"attachment-\(width).png"))
            }
        }
    }

    static func checkParticipantActions(person: WhatsAppMention, saved: ContactEntity, group: EntityProfile) {
        let byNumber = EntityProfile(reference: EntityReference.whatsAppParticipant("15550100123@s.whatsapp.net", name: person.name)!, contact: nil)
        let byLinkedNumber = EntityProfile(reference: EntityReference.whatsAppParticipant("15550100124@s.whatsapp.net", name: "+15550100124")!, contact: nil)
        let byIdentity = EntityProfile(reference: EntityReference.whatsAppParticipant("456@lid", name: person.name)!, contact: nil)
        precondition(byNumber.whatsAppPerson == "15550100123@s.whatsapp.net" && byIdentity.whatsAppPerson == "456@lid")
        precondition(group.whatsAppPerson == nil && group.unsavedContact == nil)
        precondition(byNumber.unsavedContact == EntityContactDraft(name: person.name, phone: "+15550100123"))
        precondition(byLinkedNumber.unsavedContact == EntityContactDraft(name: nil, phone: "+15550100124"))
        precondition(byIdentity.unsavedContact == nil, "A participant with no known number offers to save one")
        var names = WhatsAppNames()
        try! names.mergePairs(Data(#"{"success":true,"data":[{"input":"456@lid","jid":"15550100126@s.whatsapp.net","lid":"456@lid","resolved":true}]}"#.utf8))
        let byMappedIdentity = EntityProfile(reference: EntityReference.whatsAppParticipant(names.key("456@lid"), name: person.name)!, contact: nil)
        precondition(byMappedIdentity.whatsAppPerson == "15550100126@s.whatsapp.net")
        precondition(byMappedIdentity.unsavedContact == EntityContactDraft(name: person.name, phone: "+15550100126"), "A linked identity with a known number cannot be saved")
        precondition(EntityProfile(reference: byNumber.reference, contact: saved).unsavedContact == nil, "A saved person offers to be saved again")
        let caller = EntityProfile(reference: EntityReference(endpoint: .phone("+1 (555) 010-0125"), name: "Unknown caller", context: "Phone"), contact: nil)
        precondition(caller.unsavedContact == EntityContactDraft(name: "Unknown caller", phone: "+15550100125") && caller.whatsAppPerson == nil)
        precondition(EntityProfile(reference: EntityReference(endpoint: .email("noor@plan.example"), name: person.name, context: "Guest"), contact: nil).unsavedContact == nil)
        precondition(EntityContactDraft.personName("  +1 555 010 0123 ") == nil && EntityContactDraft.personName("🌿") == nil)
        let draft = byNumber.unsavedContact!
        let contact = draft.contact
        precondition(contact.givenName == "Noor" && contact.familyName == "Haddad")
        precondition(contact.phoneNumbers.map(\.value.stringValue) == ["+15550100123"] && contact.phoneNumbers.first?.label == CNLabelPhoneNumberMobile)
        let card = try! CNContactVCardSerialization.contacts(with: draft.vCard!)
        precondition(card.count == 1 && card[0].givenName == "Noor" && card[0].familyName == "Haddad")
        precondition(card[0].phoneNumbers.map(\.value.stringValue) == ["+15550100123"])
        let unnamed = EntityContactDraft(name: nil, phone: "+15550100124").contact
        precondition(unnamed.givenName.isEmpty && unnamed.familyName.isEmpty && unnamed.phoneNumbers.count == 1)
    }

    @MainActor static func checkCard() async throws {
        let person = WhatsAppMention(range: .init(location: 0, length: 12), jid: "15550100123@s.whatsapp.net", name: "Noor Haddad")
        let mention = EntityReference(endpoint: .whatsApp(person.jid), name: person.name, context: "WhatsApp", phone: person.phone, allowsMatching: false)
        let guest = EntityReference(endpoint: .email("noor@plan.example"), name: person.name, context: "Guest · Accepted", allowsMatching: false)
        let identity = EntityReference(endpoint: .whatsApp("456@lid"), name: person.name, context: "WhatsApp", allowsMatching: false)
        try await renderCard(mention, appearance: .darkAqua, filename: "contact-card", labels: [person.name, "Message", "Add to Contacts", "5550100123"], openChat: {})
        try await renderCard(identity, appearance: .aqua, filename: "identity-card", labels: [person.name, "Message"], missing: ["Add to Contacts"], openChat: {})
        try await renderCard(guest, appearance: .aqua, filename: "guest-card", labels: [person.name, "Accepted", "noor@plan.example"], missing: ["Add to Contacts"])
    }

    @MainActor static func renderCard(_ reference: EntityReference, appearance: NSAppearance.Name, filename: String,
                                      labels expected: [String], missing: [String] = [], openChat: (() -> Void)? = nil) async throws {
        let host = NSHostingView(rootView: EntityCard(reference: reference, openChat: openChat).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        for _ in 0..<15 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let size = host.fittingSize
        precondition(size.width == 288 && (70...320).contains(size.height))
        window.setContentSize(size)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let recognition = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([recognition])
        let labels = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        precondition(expected.allSatisfy { labels.contains($0) }, "Contact card contents missing: \(labels)")
        precondition(!missing.contains { labels.contains($0) }, "Contact card shows \(missing): \(labels)")
        if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path).appending(path: filename + ".png"))
        }
    }

    @MainActor static func checkLayout() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let texts = ["The updated screens are ready.", "Thanks, I’ll review them today."]
        let rows = texts.enumerated().map { index, text in
            ["ChatJID": "123@g.us", "SenderJID": "456@lid", "MsgID": String(index), "SenderName": "Noor Haddad",
             "FromMe": index == 1, "Text": text, "DisplayText": text, "MediaType": "", "Revoked": false, "DeletedForMe": false] as [String: Any]
        }
        let messages = try JSONDecoder().decode([WhatsAppText].self, from: JSONSerialization.data(withJSONObject: rows))
        func greenBubbleWidth(_ text: String) throws -> Int {
            let row: [String: Any] = [
                "ChatJID": "123@g.us", "SenderJID": "456@lid", "MsgID": "size",
                "SenderName": "Noor Haddad", "FromMe": true, "Text": text,
                "DisplayText": text, "MediaType": "", "Revoked": false, "DeletedForMe": false,
                "DeliveredTo": 1
            ]
            let message = try JSONDecoder().decode(WhatsAppText.self, from: JSONSerialization.data(withJSONObject: row))
            let host = NSHostingView(rootView: MacMessageBubble(message: message, sender: "You", reactions: [:], canReact: false) { _ in }
                .frame(width: 640, height: 160).background(.white).environment(\.colorScheme, .light))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 160),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var green = IndexSet()
            for x in 0..<bitmap.pixelsWide {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                    guard let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          rgb.greenComponent > rgb.redComponent + 0.08,
                          rgb.greenComponent > rgb.blueComponent + 0.08 else { continue }
                    green.insert(x)
                    break
                }
            }
            return Int(CGFloat(green.count) * 640 / CGFloat(bitmap.pixelsWide))
        }
        let short = try greenBubbleWidth("Sure!")
        let long = try greenBubbleWidth(String(repeating: "The studio is open for review. ", count: 8))
        precondition((30...148).contains(short) && (340...460).contains(long), "Bubble widths: short \(short), long \(long)")
        for message in messages {
            func height(_ reactions: [String: String]) -> CGFloat {
                NSHostingView(rootView: MacMessageBubble(message: message, sender: "Noor", reactions: reactions,
                                                         canReact: true) { _ in }.frame(width: 320)).fittingSize.height
            }
            let addedHeight = height(["one": "👍", "two": "❤️"]) - height([:])
            precondition(abs(addedHeight - 14) <= 1, "Reaction badge must reserve 14 points, got \(addedHeight)")
        }
        for (width, height, selected) in [(918, 728, false), (918, 728, true), (640, 480, true)] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: height)
            let selection = Selection()
            let host = NSHostingView(rootView: Fixture(messages: messages, selection: selection))
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            host.layoutSubtreeIfNeeded()
            func descendants(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(descendants) }
            func listWidth() -> CGFloat {
                descendants(host).compactMap { $0 as? NSScrollView }.first!.bounds.width
            }
            let split = descendants(host).compactMap { $0 as? NSSplitView }.first!
            let maximum = split.maxPossiblePositionOfDivider(at: 0)
            split.setPosition(maximum - 1, ofDividerAt: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            precondition(listWidth() <= CGFloat(width) * 0.52 + 1, "Conversation list can squeeze the reader")
            split.setPosition(min(CGFloat(width) * 0.40, maximum), ofDividerAt: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            let initialWidth = listWidth()
            for (value, wide) in [(true, false), (true, true), (false, false), (true, true), (selected, false)] {
                selection.selected = value
                selection.wideContent = wide
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                host.layoutSubtreeIfNeeded()
                precondition(abs(listWidth() - initialWidth) <= 1 && listWidth() <= CGFloat(width) * 0.52,
                             "Selection changed list width from \(initialWidth) to \(listWidth()) at \(width)")
            }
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

    struct ScrollPinMetrics: Equatable {
        let bottomGap: CGFloat
        let topInsetOffset: CGFloat
        let contentHeight: CGFloat
    }

    @MainActor final class ScrollPinModel: ObservableObject {
        @Published var items: [WhatsAppInbox.ChatItem] = []
        @Published var pending: [WhatsAppPendingMessage] = []
        @Published var unconfirmed = true
        @Published var earlierPage: String?
        @Published var pinnedToLatest = true
        @Published var atLatest = false
        @Published var scrollToLatestTrigger = 0
        @Published var prependAnchor: String?
        @Published var lastMetrics = ScrollPinMetrics(bottomGap: 0, topInsetOffset: 0, contentHeight: 0)

        func setMessages(_ messages: [WhatsAppText], names: WhatsAppNames) {
            items = WhatsAppInbox.chatItems(messages, names: names)
        }

        func jumpToLatest() {
            pinnedToLatest = true
            prependAnchor = nil
            earlierPage = nil
            scrollToLatestTrigger += 1
        }

        func loadEarlier(_ page: String) {
            prependAnchor = items.first?.id
            pinnedToLatest = false
            earlierPage = page
        }
    }

    struct ScrollPinFixture: View {
        private static let bottomAnchor = "__latest_anchor__"
        @ObservedObject var model: ScrollPinModel
        @State private var bottomPinAttempts = 0
        @State private var lastSeenMetrics = ScrollPinMetrics(bottomGap: 0, topInsetOffset: 0, contentHeight: 0)

        private func scrollToBottom(_ proxy: ScrollViewProxy) {
            if model.earlierPage == nil {
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            } else if let latest = model.items.last?.id {
                proxy.scrollTo(latest, anchor: .bottom)
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(model.items) { item in
                                    VStack(alignment: .leading, spacing: 10) {
                                        if item.startsDay, let date = item.message.Timestamp {
                                            Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                                                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                                        }
                                        MacMessageBubble(message: item.message,
                                                         sender: item.message.FromMe ? "You" : "Noor Haddad",
                                                         showsSender: false,
                                                         showsTime: item.endsSenderRun,
                                                         reactions: [:],
                                                         canReact: false) { _ in }
                                    }
                                    .id(item.id)
                                }
                                if model.earlierPage == nil {
                                    ForEach(model.pending) { entry in
                                        MacMessageBubble(
                                            message: entry.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net"),
                                            sender: "You",
                                            showsSender: false,
                                            showsTime: true,
                                            reactions: [:],
                                            canReact: false,
                                            statusFooter: AnyView(WhatsAppPendingFooter(
                                                pending: entry,
                                                onRetry: {},
                                                onCheck: {},
                                                onDismiss: {}
                                            ))
                                        ) { _ in }
                                        .id(entry.id)
                                    }
                                }
                            }
                            if model.earlierPage == nil {
                                Color.clear.frame(height: 1).id(Self.bottomAnchor)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onScrollGeometryChange(for: ScrollPinMetrics.self) { geo in
                        ScrollPinMetrics(
                            bottomGap: max(0, geo.contentSize.height - geo.visibleRect.maxY),
                            topInsetOffset: geo.contentOffset.y + geo.contentInsets.top,
                            contentHeight: geo.contentSize.height
                        )
                    } action: { _, metrics in
                        lastSeenMetrics = metrics
                        model.lastMetrics = metrics
                        let nearBottom = metrics.bottomGap <= 8
                        model.atLatest = nearBottom
                        if model.pinnedToLatest && model.earlierPage == nil {
                            if nearBottom {
                                bottomPinAttempts = 0
                            } else if metrics.contentHeight > 0 && bottomPinAttempts < 6 {
                                bottomPinAttempts += 1
                                DispatchQueue.main.async {
                                    guard model.pinnedToLatest && model.earlierPage == nil else { return }
                                    scrollToBottom(proxy)
                                }
                            }
                        }
                    }
                    .onChange(of: model.items.map(\.id) + (model.earlierPage == nil ? model.pending.map(\.id) : [])) { oldIDs, newIDs in
                        if model.earlierPage == nil {
                            if model.pinnedToLatest && !newIDs.isEmpty {
                                bottomPinAttempts = 0
                                scrollToBottom(proxy)
                                DispatchQueue.main.async {
                                    guard model.pinnedToLatest && model.earlierPage == nil else { return }
                                    scrollToBottom(proxy)
                                }
                            }
                        } else if let anchor = model.prependAnchor, oldIDs != newIDs, newIDs.contains(anchor) {
                            model.prependAnchor = nil
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                    }
                    .onChange(of: model.scrollToLatestTrigger) { _, _ in
                        bottomPinAttempts = 0
                        scrollToBottom(proxy)
                        DispatchQueue.main.async {
                            guard model.pinnedToLatest && model.earlierPage == nil else { return }
                            scrollToBottom(proxy)
                        }
                    }
                    .defaultScrollAnchor(.bottom)
                    .defaultScrollAnchor(.top, for: .alignment)
                }
                Divider()
                if model.unconfirmed {
                    Text("Send unconfirmed. Check the conversation before sending again.")
                    Button("I’ve checked the conversation") { model.unconfirmed = false }
                }
                TextField("Message via WhatsApp", text: .constant(""))
                    .padding(10)
            }
        }
    }

    @MainActor static func checkScrollPinning() async throws {
        let jid = "15550001111@s.whatsapp.net"
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        let formatter = ISO8601DateFormatter()
        let rows: [[String: Any]] = (0..<95).map { index in
            let date = base.addingTimeInterval(Double(index) * 10_800)
            let body = index.isMultiple(of: 5)
                ? String(repeating: "Following up on item \(index) for the rollout. ", count: 3)
                : "Update \(index) from the scheduling thread."
            return [
                "ChatJID": jid,
                "SenderJID": index.isMultiple(of: 2) ? jid : "15550009999@s.whatsapp.net",
                "MsgID": String(format: "msg-%03d", index),
                "SenderName": index.isMultiple(of: 2) ? "Noor Haddad" : "You",
                "FromMe": !index.isMultiple(of: 2),
                "Text": body,
                "DisplayText": body,
                "Timestamp": formatter.string(from: date),
                "MediaType": "",
                "Revoked": false,
                "DeletedForMe": false,
            ]
        }
        let payload = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": rows]])
        let all = try WhatsAppInbox.records(payload)
        let names = WhatsAppNames()
        let model = ScrollPinModel()
        let host = NSHostingView(rootView: ScrollPinFixture(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.layoutIfNeeded()

        func settle(_ duration: TimeInterval = 0.25) async throws {
            let steps = max(1, Int((duration / 0.02).rounded()))
            for _ in 0..<steps {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            host.layoutSubtreeIfNeeded()
        }

        try await settle(0.08)
        let timeline39 = WhatsAppInbox.timeline(records: Array(all[50..<89].reversed()), cursor: "p1", in: jid, names: names)
        model.setMessages(timeline39.messages, names: names)
        precondition(model.items.count == 39)
        try await settle(0.35)
        precondition(model.lastMetrics.bottomGap <= 2 && model.atLatest,
                     "Initial 39 load gap \(model.lastMetrics.bottomGap)")

        let timeline40 = WhatsAppInbox.timeline(records: Array(all[50..<90].reversed()), cursor: "p1", in: jid, names: names)
        model.setMessages(timeline40.messages, names: names)
        try await settle(0.2)
        precondition(model.lastMetrics.bottomGap <= 2,
                     "Append 1 gap \(model.lastMetrics.bottomGap)")

        let timeline41 = WhatsAppInbox.timeline(records: Array(all[50..<91].reversed()), cursor: "p1", in: jid, names: names)
        model.setMessages(timeline41.messages, names: names)
        try await settle(0.2)
        precondition(model.lastMetrics.bottomGap <= 2,
                     "Append 2 gap \(model.lastMetrics.bottomGap)")

        model.unconfirmed = false
        model.jumpToLatest()
        let timeline42 = WhatsAppInbox.timeline(records: Array(all[50..<92].reversed()), cursor: "p1", in: jid, names: names)
        precondition(timeline42.messages.last?.id == "msg-091")
        model.setMessages(timeline42.messages, names: names)
        try await settle(0.25)
        precondition(model.lastMetrics.bottomGap <= 2 && model.atLatest,
                     "Unconfirmed dismissal gap \(model.lastMetrics.bottomGap)")

        model.loadEarlier("p1")
        let timeline92 = WhatsAppInbox.timeline(records: Array(all[0..<92].reversed()), cursor: nil, in: jid, names: names)
        model.setMessages(timeline92.messages, names: names)
        try await settle(0.3)
        precondition(model.lastMetrics.bottomGap > 500,
                     "Prepending 50 earlier items jumped to bottom (gap \(model.lastMetrics.bottomGap))")

        model.jumpToLatest()
        model.setMessages(timeline42.messages, names: names)
        try await settle(0.3)
        precondition(model.lastMetrics.bottomGap <= 2 && model.atLatest,
                     "Back to latest gap \(model.lastMetrics.bottomGap)")

        let optimistic = WhatsAppPendingMessage(
            id: "pending-opt-1",
            account: "acct-1",
            chatJID: jid,
            text: "Optimistic reply on the way",
            createdAt: base.addingTimeInterval(95 * 10_800),
            status: .sending
        )
        model.pending = [optimistic]
        try await settle(0.3)
        precondition(model.lastMetrics.bottomGap <= 2 && model.atLatest,
                     "Optimistic append gap \(model.lastMetrics.bottomGap)")

        model.pending = []
        let timeline43 = WhatsAppInbox.timeline(records: Array(all[50..<93].reversed()), cursor: "p1", in: jid, names: names)
        model.setMessages(timeline43.messages, names: names)
        try await settle(0.25)
        precondition(model.lastMetrics.bottomGap <= 2 && model.atLatest,
                     "Optimistic reconcile gap \(model.lastMetrics.bottomGap)")
        print("WhatsApp scroll pinning verified (final gap \(model.lastMetrics.bottomGap))")
    }

    @MainActor static func checkPendingBubbles() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let states: [(WhatsAppPendingMessage.Status, String?, [String])] = [
            (.sending, nil, ["Sending optimistically"]),
            (.failed, "Offline", ["Not accepted", "Offline", "Retry", "Dismiss"]),
            (.unconfirmed, nil, ["Needs check", "Delivery unconfirmed", "Check", "Dismiss"]),
        ]
        for (index, (status, error, expected)) in states.enumerated() {
            let entry = WhatsAppPendingMessage(
                id: "p-render-\(index)",
                account: "acct-1",
                chatJID: "15550001111@s.whatsapp.net",
                text: expected[0],
                createdAt: now,
                status: status,
                errorMessage: error
            )
            let bubble = MacMessageBubble(
                message: entry.asWhatsAppText(senderJID: "15550009999@s.whatsapp.net"),
                sender: "You",
                showsSender: false,
                showsTime: true,
                reactions: [:],
                canReact: false,
                statusFooter: AnyView(WhatsAppPendingFooter(pending: entry, onRetry: {}, onCheck: {}, onDismiss: {}))
            ) { _ in }
            .padding()
            .frame(width: 360)
            .background(Color(nsColor: .windowBackgroundColor))

            let host = NSHostingView(rootView: bubble)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.layoutIfNeeded()
            if status == .sending {
                try await Task.sleep(for: .milliseconds(320))
                host.layoutSubtreeIfNeeded()
            }
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([request])
            let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            precondition(recognized.localizedCaseInsensitiveContains("Retry") == entry.canRetry)
            precondition(expected.allSatisfy { recognized.localizedCaseInsensitiveContains($0) },
                         "Missing pending bubble text for \(status): got '\(recognized)'")
        }
        print("Pending WhatsApp bubble rendering verified")
    }

    @MainActor final class EditorBox: ObservableObject {
        @Published var text = ""
        @Published var focused = false
        @Published var focusRequest = 0
    }

    private struct EditorHarness: View {
        @ObservedObject var box: EditorBox

        var body: some View {
            MacWhatsAppTextEditor(
                text: $box.text,
                placeholder: "Message via WhatsApp",
                minLines: 1,
                maxLines: 8,
                isFocused: $box.focused,
                focusRequest: box.focusRequest
            )
            .frame(width: 340)
        }
    }

    @MainActor static func checkWhatsAppComposer() async throws {
        func descendants(_ node: NSView) -> [NSView] {
            [node] + node.subviews.flatMap(descendants)
        }

        let box = EditorBox()
        let host = NSHostingView(rootView: EditorHarness(box: box))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 340, height: 240),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()

        let scrollView = descendants(host).compactMap { $0 as? MacWhatsAppScrollView }.first!
        let textView = scrollView.textView
        let singleLineHeight = scrollView.fittingSize.height
        precondition((28...46).contains(singleLineHeight), "Unexpected single-line height \(singleLineHeight)")
        precondition(!scrollView.hasVerticalScroller)

        box.text = "Line 1\n"
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        let trailingNewlineHeight = host.fittingSize.height
        precondition(trailingNewlineHeight > singleLineHeight + 6,
                     "Trailing newline did not grow (\(trailingNewlineHeight) vs \(singleLineHeight))")
        precondition(!scrollView.hasVerticalScroller)

        box.text = "Line 1\nLine 2\nLine 3\nLine 4"
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        let fourLineHeight = host.fittingSize.height
        precondition(fourLineHeight > trailingNewlineHeight + 12,
                     "4 lines did not grow (\(fourLineHeight) vs \(trailingNewlineHeight))")
        precondition(!scrollView.hasVerticalScroller)

        box.text = (1...14).map { "Line \($0)" }.joined(separator: "\n")
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        let overflowHeight = host.fittingSize.height
        precondition(overflowHeight > fourLineHeight && overflowHeight <= 195,
                     "Overflow height out of range: \(overflowHeight)")
        precondition(scrollView.hasVerticalScroller)

        box.text = ""
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        let resetHeight = host.fittingSize.height
        precondition(abs(resetHeight - singleLineHeight) <= 1,
                     "Reset height mismatch (\(resetHeight) vs \(singleLineHeight))")
        precondition(!scrollView.hasVerticalScroller)

        var submitCount = 0
        var cancelCount = 0
        textView.string = "Hello"
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        textView.onSubmit = { submitCount += 1 }
        textView.onCancel = { cancelCount += 1 }
        precondition(window.makeFirstResponder(textView))

        func key(_ keyCode: UInt16, chars: String, modifiers: NSEvent.ModifierFlags) {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: keyCode
            )!
            textView.keyDown(with: event)
        }

        key(36, chars: "\r", modifiers: [])
        precondition(submitCount == 1 && textView.string == "Hello")

        key(36, chars: "\r", modifiers: [.shift])
        precondition(submitCount == 1 && textView.string == "Hello\n")

        key(36, chars: "\r", modifiers: [.option])
        precondition(submitCount == 1 && textView.string == "Hello\n\n")

        key(36, chars: "\r", modifiers: [.command])
        precondition(submitCount == 2 && textView.string == "Hello\n\n")

        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(textView.hasMarkedText())
        key(36, chars: "\r", modifiers: [])
        precondition(submitCount == 2)
        textView.unmarkText()

        key(53, chars: "\u{1B}", modifiers: [])
        precondition(cancelCount == 1)

        let suite = "test.whatsApp.composer." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var presenceEvents: [Bool] = []
        let controller = MacWhatsAppDraftController(
            draftKey: "whatsAppDraft:acct:123@g.us",
            defaults: defaults
        ) { presenceEvents.append($0) }

        controller.setQuote(id: "q1", sender: "456@lid", name: "Noor Haddad", preview: "Review tomorrow?")
        precondition(controller.focusRequest == 1)
        precondition(defaults.string(forKey: controller.draftKey + ".quote") == "q1")
        controller.clearQuote()
        precondition(controller.quoteID.isEmpty && defaults.string(forKey: controller.draftKey + ".quote") == nil)

        _ = controller.applyEdit("Hey ", isGroup: false)
        precondition(!controller.applyEdit("Hey @", isGroup: false))
        _ = controller.applyEdit("Hey ", isGroup: true)
        precondition(controller.applyEdit("Hey @", isGroup: true))
        controller.insertMention(jid: "15550100123@s.whatsapp.net", name: "Noor Haddad")
        precondition(controller.text == "Hey @Noor Haddad " && controller.mentions.count == 1)
        precondition(controller.focusRequest == 2 && presenceEvents == [true])
        precondition(defaults.string(forKey: controller.draftKey) == "Hey @Noor Haddad ")

        _ = controller.applyEdit("Hi! Hey @Noor Haddad ", isGroup: true)
        precondition(controller.mentions.count == 1 && controller.mentions[0].range.location == 8)
        _ = controller.applyEdit("Hi! Hey @Noor Haddad there", isGroup: true)
        precondition(controller.mentions.count == 1 && controller.mentions[0].range.location == 8)
        controller.flush()
        precondition(defaults.string(forKey: controller.draftKey) == "Hi! Hey @Noor Haddad there")

        controller.beginMention()
        precondition(controller.text == "Hi! Hey @Noor Haddad there @")
        _ = controller.applyEdit("Hi! Hey @Noor Haddad there @Am", isGroup: true)
        controller.insertMention(jid: "789@lid", name: "Amal")
        precondition(controller.text == "Hi! Hey @Noor Haddad there @Amal ")
        precondition(controller.mentions.count == 2 && controller.mentions.last?.jid == "789@lid")

        _ = controller.applyEdit("", isGroup: false)
        controller.applySuggestion("Suggested text")
        precondition(controller.text == "Suggested text")
        controller.setQuote(id: "q2", sender: "456@lid", name: "Noor Haddad", preview: "Review tomorrow?")
        controller.setAttachment(URL(filePath: "/tmp/Proposal.pdf"))
        _ = controller.applyEdit("First point\nSecond point", isGroup: false)

        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let composer = MacWhatsAppComposer(
                controller: controller,
                isGroup: true,
                online: true,
                sending: false,
                unconfirmed: false,
                drafting: false,
                onTriggerMention: {},
                onSend: {},
                onAttachmentBlockedByMentions: {}
            ) { _ in
                Button("Attach file…") {}
            }
            .padding()
            .frame(width: 400)
            .background(Color(nsColor: .windowBackgroundColor))

            let composerHost = NSHostingView(rootView: composer)
            let composerSize = composerHost.fittingSize
            precondition((90...280).contains(composerSize.height),
                         "Unexpected composer height \(composerSize.height)")
            let composerWindow = NSWindow(
                contentRect: CGRect(origin: .zero, size: composerSize),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            composerWindow.appearance = NSAppearance(named: appearance)
            composerWindow.contentView = composerHost
            composerWindow.layoutIfNeeded()
            composerHost.layoutSubtreeIfNeeded()
            let bitmap = composerHost.bitmapImageRepForCachingDisplay(in: composerHost.bounds)!
            composerHost.cacheDisplay(in: composerHost.bounds, to: bitmap)
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: bitmap.cgImage!).perform([recognition])
            let ocr = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            precondition(
                ocr.localizedCaseInsensitiveContains("Noor Haddad") &&
                    ocr.localizedCaseInsensitiveContains("Proposal") &&
                    ocr.localizedCaseInsensitiveContains("Second point"),
                "Missing expected composer content in OCR: '\(ocr)'"
            )
            if let path = ProcessInfo.processInfo.environment["BANANA_MESSAGES_RENDER_DIR"] {
                let suffix = appearance == .darkAqua ? "dark" : "light"
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: URL(filePath: path).appending(path: "composer-" + suffix + ".png"))
            }
        }

        controller.clearAfterSend()
        precondition(controller.text.isEmpty && controller.attachment == nil && controller.quoteID.isEmpty)
        precondition(defaults.string(forKey: controller.draftKey) == nil && presenceEvents.last == false)
        print("WhatsApp composer editor and card verified")
    }
}
