
extension View {
    func iconButton() -> some View { buttonStyle(.plain) }
    func editingFormStyle() -> some View { formStyle(.grouped).scrollContentBackground(.hidden) }
}

struct WhatsAppPrivateReplyContext: Equatable, Sendable {
    var groupJID: String
    var groupName: String
    var messageID: String
    var senderJID: String
    var senderName: String
    var excerpt: String

    func formattedOutgoingText(_ reply: String) -> String { reply }
}

struct PageMenu<Items: View, MenuLabel: View>: View {
    @ViewBuilder var items: Items
    @ViewBuilder var label: MenuLabel
    var body: some View { Menu { items } label: { label } }
}

enum AppSection { case mail }

struct ReportedConversation {
    var service, kind, transport: String
    var online: Bool
    var messageIDs, waiting: [String]
}

struct ProvidesConversationReport: ViewModifier {
    let page: AppSection
    let reported: () -> ReportedConversation
    func body(content: Content) -> some View { content }
}

@MainActor final class MacWhatsAppActivity: ObservableObject {
    var labels = [String: String]()
}

@MainActor final class MacWhatsAppAccount: ObservableObject, MacWhatsAppChatDirectory {
    enum Connection: Equatable { case online, linking, qr(String), failed }
    let accountID: String? = "gallery"
    let activity = MacWhatsAppActivity()
    var connection = Connection.online
    let sendingThreads = Set<String>()
    var names = WhatsAppNames()
    let recovery = WhatsAppRecovery()
    let refreshID = 0
    struct SearchDestination: Equatable {
        let account, chat, message: String
    }
    var searchDestination: SearchDestination?
    var pendingPrivateReply: (chatJID: String, context: WhatsAppPrivateReplyContext)?
    var selected: WhatsAppChat?
    let unreadChats: [WhatsAppChat] = []
    var pending: [WhatsAppPendingMessage] = []
    private let groups = ["Design group", "Project group"].enumerated().map {
        WhatsAppChat(jid: "\($0.offset + 1)@g.us", name: $0.element, kind: "group", last_message_ts: .now, archived: false, unread: false)
    }
    var reviewChat: WhatsAppChat?
    var chats: [WhatsAppChat] { groups.map { $0.id == reviewChat?.id ? reviewChat ?? $0 : $0 } }
    func profilePhoto(for jid: String, full: Bool) async -> CGImage? {
        guard jid == "456@lid" else { return nil }
        return try? MacWhatsAppPhoto.thumbnail(at: URL(filePath: CommandLine.arguments[2]).appending(path: "first.jpg"))
    }
    func openDirectChat(for jid: String) -> (() -> Void)? { nil }
    func unreadDivider(for chat: WhatsAppChat) -> WhatsAppInbox.UnreadDivider? { WhatsAppInbox.UnreadDivider(chat: chat, shownRead: nil) }
    var data = Data()
    var olderData = Data()
    func read(_ action: WhatsAppAction, account: String) async throws -> Data { if case .earlier = action { return olderData }; return data }
    func resolveNames(_ ids: Set<String>, account: String) async {}
    func resolveReceiptIdentity(_ data: Data, target: String, account: String) async {}
    func rememberHistory(_ records: [WhatsAppText]) { names.rememberSenders(records) }
    var members = ["456@lid"]
    func roster(in chat: String, account: String) async -> [String] { members }
    func perform(_ action: WhatsAppAction, in chat: String, account: String) async -> Bool { preconditionFailure() }
    func markRead(chat: String, through message: String, account: String) async -> Bool { false }
    func recordRead(chat: String, through message: String?, account: String, read isRead: Bool = true) -> UUID? { nil }
    func pendingMessages(in chat: String, account: String) -> [WhatsAppPendingMessage] {
        pending.filter { $0.chatJID == chat && $0.account == account }
    }
    func reconcileOutbox(with messages: [WhatsAppText], in chat: String, account: String) {}
    func retryPending(id: String) { preconditionFailure() }
    func dismissPending(id: String) { preconditionFailure() }
    func enqueueSend(
        text: String, wireText: String?, to chat: WhatsAppChat, account: String,
        quoteID: String, quoteSender: String, quoteAuthor: String?, quoteExcerpt: String?,
        attachmentPath: String?, attachmentName: String?, mentionJIDs: [String], mentions: [WhatsAppMention]
    ) -> WhatsAppPendingMessage? { preconditionFailure() }
    func recordDraft(_ chat: WhatsAppChat, account: String, hasText: Bool) {}
    var outbox = WhatsAppOutbox()
    func reportedWaiting(in chat: String, account: String) -> [String] { [] }
    func pendingReaction(to message: String, in chat: String, account: String) -> WhatsAppPendingReaction? {
        outbox.reaction(to: message, in: chat, account: account, names: names)
    }
    func enqueueReaction(_ emoji: String, to message: WhatsAppText, sender: String, account: String) -> WhatsAppPendingReaction? { preconditionFailure() }
    func retryReaction(id: String) { preconditionFailure() }
    func dismissReaction(id: String) { preconditionFailure() }
    func reconcileReactions(_ confirmed: [String: [String: String]], in chat: String, account: String) {}
    func inlineMedia(_ message: WhatsAppText, account: String, recover: Bool) async throws -> URL {
        guard let file = message.BananaMediaFile else { throw CocoaError(.fileNoSuchFile) }
        return URL(filePath: CommandLine.arguments[2]).appending(path: file)
    }
}

private extension WhatsAppConversationView {
    @MainActor func surface(_ mode: String, message: WhatsAppText?, defaults: UserDefaults) -> AnyView {
        var view = self
        view._target = State(initialValue: message)
        view._originalID = State(initialValue: message?.id ?? "")
        view._editText = State(initialValue: "The updated screens are ready.")
        view._reactions = State(initialValue: [message?.id ?? "": ["456@lid":"👍"]])
        let person = CNMutableContact()
        person.givenName = "Noor"
        person.familyName = "Haddad"
        person.emailAddresses = [CNLabeledValue(label: CNLabelWork, value: "noor@plan.example" as NSString)]
        view._sharedContact = State(initialValue: person)
        let media = URL(filePath: CommandLine.arguments[2])
        switch mode {
        case "hover":
            if let message { return AnyView(view.bubble(message).showingReactionButton().padding()) }
        case "vote-change", "vote-retract", "vote-pending":
            if let poll = message?.BananaPoll {
                let ballot = MacPollView(poll: poll, mine: ["Friday"], online: true, ballotKey: "gallery.ballot") { _ in }
                return AnyView(ballot.editingBallot(mode == "vote-retract" ? [] : ["Tuesday"]).padding())
            }
        case "voice-recording", "voice-review":
            let sample = mode == "voice-review" ? media.appending(path: UUID().uuidString + ".wav") : nil
            if let sample { try? FileManager.default.copyItem(at: media.appending(path: "note.wav"), to: sample) }
            return AnyView(WhatsAppVoiceNote { _ in false }.previewRecording(file: sample, recording: sample == nil))
        case "video-controls", "audio-controls":
            if let message {
                let file = media.appending(path: mode == "video-controls" ? "clip.mp4" : "note.wav")
                return AnyView(MacWhatsAppAttachment(message: message) { _ in file }.previewPlayback(file).padding())
            }
        default: break
        }
        if mode == "mention" {
            view._showsMentions = State(initialValue: true)
            view._rosterLoaded = State(initialValue: true)
            view._memberIDs = State(initialValue: ["456@lid"])
        }
        if mode == "private-reply" {
            view._privateReply = State(initialValue: WhatsAppPrivateReplyContext(
                groupJID: chat.id, groupName: chat.name, messageID: message?.id ?? "",
                senderJID: "456@lid", senderName: "Noor Haddad", excerpt: "The updated screens are ready."
            ))
        }
        if mode == "inspector" {
            view._memberIDs = State(initialValue: ["456@lid", "100@s.whatsapp.net"])
            view._messages = State(initialValue: (try? WhatsAppInbox.records(account.data)) ?? [])
        }
        view.gallerySheet = mode
        if mode == "history-page" {
            view._earlierPage = State(initialValue: "page-2")
            view._newerRecords = State(initialValue: (try? WhatsAppInbox.records(account.data)) ?? [])
        }
        let reply = WhatsAppReply(account: accountID, jid: chat.id, defaults: defaults)
        let holder = MacWhatsAppDraftHolder(draftKey: reply.draftKey, defaults: defaults)
        if mode == "attachment-draft" { holder.controller.attachment = URL(filePath: "/Review.pdf") }
        view._draftHolder = StateObject(wrappedValue: holder)
        return AnyView(view)
    }
}

enum UnreadReview {
    static let start = Date(timeIntervalSince1970: 1_797_400_000)

    static func at(_ minute: Int) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(minute) * 60)) }

    static func rows(read: Int, unread: Int) -> [Gallery.Row] {
        var rows = (0..<read).map { index in
            index.isMultiple(of: 3)
                ? Gallery.row("Read reply \(index)", ["MsgID":"read-\(index)","FromMe":true,"SenderJID":"100@s.whatsapp.net","Timestamp":at(index)])
                : Gallery.row("Read note \(index)", ["MsgID":"read-\(index)","Timestamp":at(index)])
        }
        for index in 0..<unread {
            let minute = read + index
            switch index {
            case 1:
                rows.append(Gallery.row("[Album: 2 images]", ["MsgID":"album","Timestamp":at(minute)]))
                rows.append(Gallery.media("image","first.jpg").merging(["MsgID":"album-1","Timestamp":at(minute)]) { _, new in new })
                rows.append(Gallery.media("image","second.jpg").merging(["MsgID":"album-2","Timestamp":at(minute)]) { _, new in new })
            case 2:
                rows.append(Gallery.row("", ["MsgID":"joined","PayloadKind":"stub:GROUP_PARTICIPANT_ADD","DisplayText":"(message)","Timestamp":at(minute)]))
            case 3:
                rows.append(Gallery.row("On my way", ["MsgID":"mine","FromMe":true,"SenderJID":"100@s.whatsapp.net","Timestamp":at(minute)]))
            default:
                rows.append(Gallery.row("Unread note \(index)", ["MsgID":"unread-\(index)","Timestamp":at(minute)]))
            }
        }
        return rows
    }

    static func chat(read: Int, unread: Int, count: Int) -> WhatsAppChat {
        WhatsAppChat(jid: "1@g.us", name: "Design group", kind: "group", last_message_ts: start.addingTimeInterval(Double(read + unread - 1) * 60),
                     archived: false, unread: true, unread_count: count)
    }

    static let screens: [String: (rows: [Gallery.Row], chat: WhatsAppChat, label: String)] = [
        "unread-long": (rows(read: 12, unread: 24), chat(read: 12, unread: 24, count: 24), "23 unread messages"),
        "unread-short": (rows(read: 12, unread: 1), chat(read: 12, unread: 1, count: 1), "1 unread message"),
    ]

    @MainActor static func check(_ mode: String, _ image: NSBitmapImageRep, host: NSView) throws {
        guard screens[mode] != nil || mode == "inspector", let cgImage = image.cgImage else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        let lines: [(String, CGRect)] = (request.results ?? []).compactMap { result in result.topCandidates(1).first.map { ($0.string, result.boundingBox) } }
        func line(_ text: String) -> CGRect? { lines.first { $0.0.localizedCaseInsensitiveContains(text) }?.1 }
        let seen = lines.map(\.0)
        if mode == "inspector" {
            let read = try required(line("Unread"), "inspector: missing Unread tile in \(seen)")
            for action in ["Archive", "WhatsApp", "Timer"] {
                let tile = try required(line(action), "inspector: missing \(action) tile in \(seen)")
                precondition(abs(read.midY - tile.midY) < 0.025, "inspector: \(action) is outside the action row")
            }
            let media = try required(line("Recent photos"), "inspector: missing photos in \(seen)")
            let members = try required(lines.first { $0.0.hasPrefix("Members") && $0.1.midY < media.midY }?.1,
                                       "inspector: missing member section in \(seen)")
            let owner = try required(line("+100"), "inspector: no visible owner row in \(seen)")
            let member = try required(line("Noor"), "inspector: no visible member row in \(seen)")
            precondition(media.midY > members.midY && members.midY > max(owner.midY, member.midY),
                         "inspector: roster is outside the visible content order")
            return
        }
        guard let screen = screens[mode] else { return }
        guard let band = line(screen.label) else { preconditionFailure("\(mode): no band reading \(screen.label) in \(seen)") }
        precondition(lines.contains { $0.0.hasPrefix("Read ") && $0.1.minY > band.maxY }, "\(mode): no read message above the band in \(seen)")
        let first = try required(line("Unread note 0"), "\(mode): first unread message missing in \(seen)")
        precondition(first.maxY < band.minY, "\(mode): band is not above the first unread message")
        if mode == "unread-long" {
            precondition(band.midY > 0.55, "\(mode): band sits at \(band.midY), not near the top")
            precondition(line("Unread note 23") == nil, "\(mode): opened at the latest message instead of the band")
        } else {
            precondition(first.midY < 0.35, "\(mode): latest message is not at the bottom (\(first.midY))")
        }
        let point = host.window?.convertPoint(toScreen: host.convert(CGPoint(x: band.midX * host.bounds.width, y: band.midY * host.bounds.height), to: nil)) ?? .zero
        let touched = host.accessibilityHitTest(point)
        guard let heading = accessibilityElement(WhatsAppInbox.UnreadBand.identifier, in: host) ?? touched.flatMap(labelled(screen.label)) else {
            print("\(mode): band at \(String(format: "%.2f", band.midY)); accessibility tree offscreen: \(accessibilityCount(host)) nodes, hit \(String(describing: touched))")
            return
        }
        precondition(heading.accessibilityLabel() == screen.label, "\(mode): band reads \(heading.accessibilityLabel() ?? "nothing")")
        print("\(mode): band at \(String(format: "%.2f", band.midY)), identifier \(heading.accessibilityIdentifier() ?? "none"), role \(heading.accessibilityRole()?.rawValue ?? "none"), subrole \(heading.accessibilitySubrole()?.rawValue ?? "none")")
    }

    @MainActor static func labelled(_ label: String) -> (Any) -> NSAccessibilityProtocol? {
        { element in
            var node = element as? NSAccessibilityProtocol
            while let current = node {
                if current.accessibilityLabel() == label { return current }
                node = current.accessibilityParent() as? NSAccessibilityProtocol
            }
            return nil
        }
    }

    @MainActor static func accessibilityCount(_ element: Any) -> Int {
        guard let node = element as? NSAccessibilityProtocol else { return 0 }
        return 1 + (node.accessibilityChildren() ?? []).reduce(0) { $0 + accessibilityCount($1) }
    }

    static func required<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { preconditionFailure(message) }
        return value
    }

    @MainActor static func accessibilityElement(_ identifier: String, in element: Any) -> NSAccessibilityProtocol? {
        guard let node = element as? NSAccessibilityProtocol else { return nil }
        if node.accessibilityIdentifier() == identifier { return node }
        for child in node.accessibilityChildren() ?? [] {
            if let match = accessibilityElement(identifier, in: child) { return match }
        }
        return nil
    }
}

@main struct Gallery {
    typealias Row = [String: Any]
    static func row(_ text: String, _ extra: Row = [:]) -> Row {
        ["ChatJID":"1@g.us", "MsgID":UUID().uuidString,"SenderJID":"456@lid","SenderName":"Noor Haddad","FromMe":false,"Text":text,"DisplayText":text,"MediaType":"","Revoked":false,"DeletedForMe":false,"Timestamp":"2026-01-01T12:00:00Z"].merging(extra) { _, new in new }
    }
    static func button(_ type: String, _ label: String, _ id: String) -> Row { ["type":type,"display_text":label,"id":id] }
    static func media(_ type: String, _ name: String) -> Row { row("", ["MediaType":type,"Filename":name,"BananaMediaFile":name]) }

    @MainActor static func main() async throws {
        let account = MacWhatsAppAccount()
        try account.names.setLinkedAccount(Data(#"{"success":true,"data":{"linked_jid":"100@s.whatsapp.net"}}"#.utf8))
        let poll = row("Poll", ["BananaPoll":["question":"Which day works for the review?","options":["Tuesday","Friday"],"limit":1,"incomplete":false,"ballots":["456@lid":["Friday"]]],"Buttons":[button("add_option","Add option","yes")]])
        let chat = [row("The updated screens are ready.",["MsgID":"first"]),row("The links are in the brief."),row("Thanks, I’ll review them today.", ["FromMe":true,"SenderJID":"100@s.whatsapp.net","ReadBy":2,"Edited":true])]
        let bubbleSizes = [
            row("First message in the run.", ["Timestamp":"2026-01-02T16:32:00Z"]),
            row("Second message in the run.", ["Timestamp":"2026-01-02T16:33:00Z"]),
            row("Sure!", ["FromMe":true,"SenderJID":"100@s.whatsapp.net","ReadBy":2,"Timestamp":"2026-01-02T16:35:00Z"]),
            row("I can bring the printed sketches to the studio and leave a copy on the table. There should be enough time to run through the revisions together before the review.",
                ["FromMe":true,"SenderJID":"100@s.whatsapp.net","DeliveredTo":1,"Timestamp":"2026-01-02T16:36:00Z"])
        ]
        let quote = row("I can take Friday.", ["quoted_msg_id":"first","quoted_sender_jid":"456@lid"])
        let shared = [row("Review session",["Buttons":[button("event_time","2026-01-01T15:00:00Z","date"),button("event_response","Respond","yes")]]), row("Join Design group",["Buttons":[button("join_invite","Join group","invite 4102444800")]]),row("Shared contact",["Buttons":[button("contact_card","Noor Haddad","BEGIN:VCARD")]])]
        let interactive = [row("Choose a delivery day",["Buttons":[button("list_row","Tuesday","a"),button("quick_reply","Friday","b")]]),row("Pinned message",["Buttons":[button("open_message","View pinned message","first")]]),row("Workshop materials · $24"),row("Payment requested · $12")]
        let location = row("",["BananaLocation":["latitude":51,"longitude":0,"name":"Workshop","address":"City centre","live":true]])
        let albums = [row("[Album: 2 images]"),media("image","first.jpg"),media("image","second.jpg")]
        let notices = [row("",["PayloadKind":"viewOnce"]),row("",["PayloadKind":"stub:CIPHERTEXT"]),row("",["Revoked":true]),row("",["BananaArchiveNotice":"Vote updated · Which day works?", "BananaPollTarget":"root"])]
        let rich = [row("_Review notes_\n- Read the *brief* at https://example.org/review\n- Ask @456 about Friday."),row("Forwarded update",["IsForwarded":true])]
        var screens: [(String,[Row])] = [("conversation",chat),("bubble-sizes",bubbleSizes),("mention",chat),("private-reply",chat),("reply",chat+[quote]),("attachment-draft",chat),("rich-text",rich),("album",albums),("media",[media("audio","note.wav"),media("video","clip.mp4"),media("document","Review.pdf")]),("photo",[media("image","second.jpg")]),("location",[location]),("interactive",interactive),("event-invite-contact",shared),("history-notices",notices),("ballot",[poll])]
        let added: [(String,[Row])] = [
            ("history-page",chat),("draft",chat),("quoted-draft",chat),("send-unconfirmed",chat),
            ("typing",chat),("recording-indicator",chat),("sticker",[media("sticker","sticker.webp")]),
            ("recovery",[row("",["BananaArchiveNotice":"Message still syncing…"]),row("",["BananaArchiveNotice":"Content unavailable on this device"])]),
            ("receipt-reaction",chat + [row("",["ReactionToID":"first","ReactionEmoji":"❤️"])]),
            ("group-events",["GROUP_CREATE","GROUP_PARTICIPANT_LEAVE","GROUP_PARTICIPANT_ADD"].map { row("",["PayloadKind":"stub:" + $0]) }),
            ("restricted",["requestPhoneNumberMessage","statusMentionMessage","keepInChatMessage","newsletterAdminInviteMessage"].map { row("",["PayloadKind":$0]) }),
            ("additional-content",["orderMessage","invoiceMessage","scheduledCallCreationMessage","stickerPackMessage","pollResultSnapshotMessage"].map { row("",["PayloadKind":$0]) }),
            ("missing-media",[media("image","unavailable.jpg")]),("full-profile",chat),("hidden-profile",chat),("direct",chat),("offline",chat),
            ("reaction-pending",chat),("reaction-failed",chat)
        ]
        screens += added
        screens += UnreadReview.screens.keys.sorted().map { ($0, UnreadReview.screens[$0]!.rows) }
        let delivery: [String: WhatsAppPendingMessage.Status] = [
            "pending-sending": .sending, "pending-failed": .failed,
            "pending-unconfirmed": .unconfirmed, "pending-sent": .sent
        ]
        screens += delivery.keys.sorted().map { ($0, chat) }
        if ProcessInfo.processInfo.environment["BANANA_GALLERY_STATES"] == "store-chat" {
            func at(_ minute: Int, _ text: String, _ extra: Row = [:]) -> Row {
                row(text, ["Timestamp":"2026-10-05T14:\(minute):00Z"].merging(extra) { _, new in new })
            }
            let mine: Row = ["FromMe":true,"SenderJID":"100@s.whatsapp.net","ReadBy":2]
            let jane: Row = ["SenderJID":"201@s.whatsapp.net","SenderName":"Jane Park"]
            let sam: Row = ["SenderJID":"202@s.whatsapp.net","SenderName":"Sam Lee"]
            screens = [("store-chat", [
                at(10,"The updated screens are ready.",jane),
                at(11,"Could we go through them before Thursday?",jane),
                at(14,"Thanks, I’ll review them today.",mine),
                at(16,"Tuesday at 2 works for me if you’re both free.",mine),
                at(21,"Tuesday is good.",jane),
                at(22,"Works for me too. I’ll bring the printed sketches.",sam)])]
        }
        let conversations = Set(screens.map { $0.0 })
        screens.append(("inspector", [media("image", "first.jpg"), media("image", "second.jpg")]))
        for sheet in ["poll","edit","voice","voters","reactions","original","forward","contact","addOption","timer","link","linking","qr","link-failed"] { screens.append((sheet,[poll])) }
        for mode in ["vote-change","vote-retract","vote-pending","voice-recording","voice-review","hover"] {
            screens.append((mode, mode == "hover" ? chat : [poll]))
        }
        screens.append(("video-controls",[media("video","clip.mp4")]))
        screens.append(("audio-controls",[media("audio","note.wav")]))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let selected = ProcessInfo.processInfo.environment["BANANA_GALLERY_STATES"].map { Set($0.split(separator: ",").map(String.init)) }
        for (mode, rows) in screens where selected?.contains(mode) != false {
            let suite = "gallery." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let reply = WhatsAppReply(account: "gallery", jid: account.chats[0].id, defaults: defaults)
            if ["draft","quoted-draft"].contains(mode) { defaults.set("Friday works for me.", forKey: reply.draftKey) }
            if mode == "mention" { defaults.set("@No", forKey: reply.draftKey) }
            if mode == "quoted-draft" {
                defaults.set("first", forKey: reply.draftKey + ".quote")
                defaults.set("Noor Haddad", forKey: reply.draftKey + ".quoteName")
                defaults.set("The updated screens are ready.", forKey: reply.draftKey + ".quotePreview")
            }
            if mode == "vote-pending" { defaults.set(try JSONEncoder().encode(["Tuesday"]), forKey:"gallery.ballot") }
            defaults.set(mode == "send-unconfirmed", forKey: reply.pendingKey)
            account.pending = delivery[mode].map {
                [WhatsAppPendingMessage(account: "gallery", chatJID: account.chats[0].id, text: "See you on Friday.", status: $0)]
            } ?? []
            account.outbox = WhatsAppOutbox()
            if mode.hasPrefix("reaction-") {
                let reaction = account.outbox.react("❤️", to: "first", sender: "456@lid", in: "1@g.us", account: "gallery", names: account.names)
                if mode == "reaction-failed" { account.outbox.markReactionFailed(id: reaction.id, message: "WhatsApp is offline") }
            }
            account.reviewChat = UnreadReview.screens[mode]?.chat
            account.members = mode == "store-chat" ? ["100@s.whatsapp.net", "201@s.whatsapp.net", "202@s.whatsapp.net"] : ["456@lid"]
            account.activity.labels = mode == "typing" ? ["456":"Noor is typing…"] : mode == "recording-indicator" ? ["456":"Noor is recording…"] : [:]
            account.olderData = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":[row("Earlier review notes.")],"page":[:]]])

            let projected = mode == "direct" ? rows.map { $0.merging(["ChatJID":"456@lid"]) { _, new in new } } : rows
            account.data = try JSONSerialization.data(withJSONObject: ["success":true,"data":["messages":Array(projected.reversed()),"page":[:]]])
            let target = try WhatsAppInbox.records(account.data).first
            account.rememberHistory(try WhatsAppInbox.records(account.data))
            let isChat = conversations.contains(mode)
            for (dark, compact) in isChat ? [(false,false),(true,true),(false,true),(true,false)] : [(false,false),(true,true)] {
                account.connection = mode == "qr" ? .qr("offline-fixture") : mode == "linking" ? .linking : ["offline","link-failed"].contains(mode) ? .failed : .online
                let direct = WhatsAppChat(jid:"456@lid",name:"Noor Haddad",kind:"dm",last_message_ts:.now,archived:false,unread:false)
                let content = ["full-profile","hidden-profile"].contains(mode) ? AnyView(WhatsAppProfilePhoto(jid:mode == "full-profile" ? "456@lid" : "789@lid",full:true) { Text("Photo unavailable") }.frame(width:300,height:300)) : ["qr","link","linking","link-failed"].contains(mode)
                    ? AnyView(WhatsAppLinkView(account: account,retry:{},cancel:{}))
                    : WhatsAppConversationView(account: account,accountID:"gallery",chat:mode == "direct" ? direct : UnreadReview.screens[mode]?.chat ?? account.chats[0],
                        onBack: mode == "bubble-sizes" ? {} : nil,
                        extraMenuItems: mode == "bubble-sizes" ? { AnyView(Button("Mark unread") {}) } : nil,
                        inspectorActions: mode == "inspector" ? { [
                            WhatsAppInspectorAction(id: "read", title: "Unread", accessibilityTitle: "Mark unread", symbol: "envelope.badge") {},
                            WhatsAppInspectorAction(id: "archive", title: "Archive", accessibilityTitle: "Archive", symbol: "archivebox") {}
                        ] } : nil).surface(mode,message:target,defaults:defaults)
                let setup = ["qr","link","linking","link-failed"].contains(mode)
                let fitted = isChat || setup ? nil : NSHostingView(rootView: content).fittingSize
                let width: CGFloat = mode == "store-chat" ? 760 : isChat ? (compact ? 330 : 540) : setup ? 420 : min(520, fitted?.width ?? 380)
                let height: CGFloat = isChat ? 480 : setup ? 440 : max(60, min(560, fitted?.height ?? 370))
                let view = content.defaultAppStorage(defaults).environment(\.whatsAppDirectory, account).environment(\.whatsAppPhotoSession, "gallery").frame(width:width,height:height).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark : .light)
                let host = NSHostingView(rootView:view)
                let window = NSWindow(contentRect:CGRect(x:0,y:0,width:width,height:height),styleMask:.borderless,backing:.buffered,defer:false)
                window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
                window.contentView = host
                window.layoutIfNeeded()
                try await Task.sleep(for:.milliseconds(UnreadReview.screens[mode] == nil ? 280 : 1200))
                host.layoutSubtreeIfNeeded()
                let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
                host.cacheDisplay(in:host.bounds,to:rep)
                let path = URL(filePath:CommandLine.arguments[1]).appending(path: mode + (dark == compact ? "" : compact ? "-compact" : "-wide") + (dark ? "-dark.png" : "-light.png"))
                try rep.representation(using:.png,properties:[:])!.write(to:path)
                try UnreadReview.check(mode, rep, host: host)
            }
        }
    }
}
