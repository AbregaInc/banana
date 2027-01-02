#if !BANANA_PUBLIC
import SwiftUI

enum MailRowStyle: Equatable {
    case oneLine, threeLine

    init(_ arrangement: MailArrangement) {
        self = arrangement.usesOneLineRows ? .oneLine : .threeLine
    }

    var height: CGFloat {
        switch self {
        case .oneLine: Self.scaled(DS.Mail.oneLineRow, with: .body)
        case .threeLine: Self.scaled(DS.Mail.threeLineRow, with: .subheadline)
        }
    }

    #if os(iOS)
    private static func scaled(_ base: CGFloat, with style: UIFont.TextStyle) -> CGFloat {
        let standard = UIFont.preferredFont(forTextStyle: style,
                                            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).lineHeight
        let current = UIFont.preferredFont(forTextStyle: style).lineHeight
        return MailRowHeight.scaled(base, standard: standard, current: current)
    }
    #else
    private static func scaled(_ base: CGFloat, with style: NSFont.TextStyle) -> CGFloat { base }
    #endif
}

struct MailRowView: View, Equatable {
    let id: MailConversationID
    let display: MailRowDisplay
    let style: MailRowStyle
    let height: CGFloat
    let mark: MailRowMark

    static func == (a: MailRowView, b: MailRowView) -> Bool {
        a.id == b.id && a.display == b.display && a.style == b.style && a.height == b.height && a.mark === b.mark
    }

    var body: some View {
        Group {
            switch style {
            case .oneLine: MailOneLineRow(display: display, conversationID: id, mark: mark)
            case .threeLine: MailThreeLineRow(display: display, conversationID: id, mark: mark)
            }
        }
        .frame(height: height, alignment: .top)
        .background { MailRowCursor(mark: mark) }
        .overlay(alignment: .bottom) {
            DS.Palette.separator.frame(height: 1)
                .padding(.leading, style == .threeLine ? DS.Mail.gutter + DS.Mail.face + DS.Space.m : DS.Mail.gutter)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(MailID.row(id.thread))
    }
}

struct MailRowCursor: View {
    @ObservedObject var mark: MailRowMark
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        #if os(iOS)
        if mark.hasCursor, sizeClass != .compact {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                .fill(DS.Palette.selection)
                .padding(.horizontal, DS.Space.xs)
        }
        #else
        if mark.hasCursor {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                .fill(DS.Palette.selection)
                .padding(.horizontal, DS.Space.xs)
        }
        #endif
    }
}

private struct MailOneLineRow: View {
    let display: MailRowDisplay
    var conversationID: MailConversationID? = nil
    var mark: MailRowMark? = nil

    private var isWhatsApp: Bool { conversationID?.isWhatsApp == true }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            MailUnreadDot(isUnread: display.isUnread)
            HStack(spacing: DS.Space.xs) {
                if let face = display.face {
                    MailRowFace(face: face, inline: true, conversationID: conversationID)
                        .padding(.trailing, DS.Space.xs)
                }
                Text(display.who)
                    .fontWeight(display.isUnread ? .semibold : .regular)
                    .lineLimit(1)
                if let count = display.count { MailRowCount(count: count) }
                if let count = display.chatUnreadCount { MailChatUnreadCount(count: count) }
                Spacer(minLength: 0)
            }
            .frame(width: DS.Mail.senderColumn)
            let snippet = MailRowSnippet.text(display).foregroundStyle(DS.Palette.quietText)
            (isWhatsApp ? snippet : Text("\(subject)  \u{2068}\(snippet)\u{2069}"))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let mark { MailOvernightRowIcon(mark: mark) }
            if display.statusCount > 0 { MailGlyphs(display: display) }
            Text(display.date)
                .font(.footnote).monospacedDigit().foregroundStyle(DS.Palette.quietText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: DS.Mail.dateColumn, alignment: .trailing)
        }
        .padding(.trailing, DS.Space.m)
        .frame(maxHeight: .infinity)
    }

    private var subject: Text {
        Text(display.subject)
            .fontWeight(display.isUnread ? .semibold : .regular)
            .foregroundStyle(display.subjectIsPlaceholder ? DS.Palette.quietText : Color.primary)
    }
}

struct MailThreeLineRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let display: MailRowDisplay
    var conversationID: MailConversationID? = nil
    var mark: MailRowMark? = nil

    private var isWhatsApp: Bool { conversationID?.isWhatsApp == true }

    var body: some View {
        let tighterSpacing = textSize.isAccessibilitySize
        HStack(alignment: .top, spacing: 0) {
            MailUnreadDot(isUnread: display.isUnread)
                .frame(height: DS.Mail.face)
            if let face = display.listPortrait(accessibilityText: textSize.isAccessibilitySize, isChat: isWhatsApp) {
                MailRowFace(face: face, inline: false, conversationID: conversationID)
                    .padding(.trailing, DS.Space.m)
            }
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    Text(display.who)
                        .font(.callout.weight(display.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if isWhatsApp && tighterSpacing {
                        Image(systemName: "bubble.left.fill")
                            .font(.caption)
                            .foregroundStyle(DS.Palette.success)
                            .accessibilityLabel("WhatsApp")
                    }
                    if let count = display.count { MailRowCount(count: count) }
                    if let count = display.chatUnreadCount { MailChatUnreadCount(count: count) }
                    Spacer(minLength: DS.Space.s)
                    Text(display.date).font(.footnote).monospacedDigit().foregroundStyle(DS.Palette.quietText)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if !display.subject.isEmpty || display.statusCount > 0 {
                    HStack(spacing: tighterSpacing ? DS.Space.xs : DS.Space.s) {
                        Text(display.subject)
                            .font(.subheadline.weight(display.isUnread ? .medium : .regular))
                            .foregroundStyle(display.subjectIsPlaceholder ? DS.Palette.quietText : Color.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if display.statusCount > 0 { MailGlyphs(display: display) }
                    }
                }
                MailRowSnippetLine(display: display, mark: mark, isWhatsApp: isWhatsApp)
            }
            .padding(.trailing, tighterSpacing ? DS.Space.m : DS.Space.l)
        }
        .padding(.top, DS.Space.s)
    }
}

private struct MailRowCount: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(DS.Palette.quietText)
            .lineLimit(1)
            .layoutPriority(1)
            .accessibilityLabel("\(count) messages")
    }
}

private struct MailChatUnreadCount: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background {
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                Capsule().fill(WhatsAppTheme.sendButtonFill(.light))
                #else
                Capsule().fill(DS.Palette.success)
                #endif
            }
            .fixedSize()
            .accessibilityLabel("\(count) unread messages")
    }
}

private struct MailRowFace: View {
    let face: MailFace
    let inline: Bool
    let conversationID: MailConversationID?
    private var size: CGFloat { inline ? DS.Mail.faceInline : DS.Mail.face }

    var body: some View {
        portrait.overlay(alignment: .bottomTrailing) {
            if conversationID?.isWhatsApp == true {
                Image(systemName: "bubble.left.fill")
                    .font(.system(size: inline ? size * 0.42 : size / 3))
                    .foregroundStyle(DS.Palette.success)
                    .padding(2)
                    .background(Color.mailBackground, in: Circle())
                    .accessibilityLabel("WhatsApp")
            }
        }
    }

    @ViewBuilder private var portrait: some View {
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if let jid = conversationID?.whatsAppChatJID {
            MobileWhatsAppPortrait(jid: jid, size: size) { MailFaceView(face: face, size: size) }
        } else {
            MailFaceView(face: face, size: size)
        }
        #elseif os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if let jid = conversationID?.whatsAppChatJID {
            WhatsAppProfilePhoto(jid: jid, thumbnailSize: size) { MailFaceView(face: face, size: size) }
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            MailFaceView(face: face, size: size)
        }
        #else
        MailFaceView(face: face, size: size)
        #endif
    }
}

private enum MailRowSnippet {
    static func text(_ display: MailRowDisplay) -> Text {
        if let draft = display.draft {
            if display.isAIDraft {
                let badge = Text("\(Image(systemName: "sparkles")) AI draft").foregroundStyle(DS.Palette.accent)
                return draft.isEmpty ? badge : Text("\(badge) \u{00B7} \(draft)")
            }
            if !display.showsDraftPrefix { return Text(draft) }
            let word = Text("Draft").foregroundStyle(DS.Palette.danger)
            return draft.isEmpty ? word : Text("\(word) \u{00B7} \(draft)")
        }
        if let scheduled = display.scheduled {
            return Text(scheduled).foregroundStyle(display.isLate ? DS.Palette.warning : DS.Palette.info)
        }
        if display.isSending {
            return Text("Sending\u{2026}")
        }
        if display.isKeptAfterRemoval { return Text("No longer in Gmail · Kept on this device") }
        return Text(display.snippet)
    }
}

struct MailUnreadDot: View {
    let isUnread: Bool

    var body: some View {
        ZStack {
            if isUnread {
                Circle().fill(DS.Palette.info).frame(width: DS.Row.statusDot, height: DS.Row.statusDot)
            }
        }
        .frame(width: DS.Mail.gutter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Unread")
        .accessibilityHidden(!isUnread)
    }
}

private struct MailGlyphs: View {
    let display: MailRowDisplay

    var body: some View {
        HStack(spacing: 0) {
            if display.hasAttachment { slot("paperclip", "Has attachments") }
            if display.isInvitation { slot("calendar", "Invitation") }
            if display.isStarred { slot("star.fill", "Starred", tint: DS.Mail.star) }
        }
        .frame(minWidth: DS.Mail.glyphSlot * CGFloat(display.statusCount))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func slot(_ symbol: String, _ label: LocalizedStringKey, tint: Color = .secondary) -> some View {
        Image(systemName: symbol)
            .font(.footnote)
            .foregroundStyle(tint)
            .fixedSize()
            .frame(maxWidth: .infinity)
            .accessibilityLabel(Text(label))
    }
}

private struct MailOvernightRowIcon: View {
    @ObservedObject var mark: MailRowMark

    var body: some View {
        if let kind = mark.overnightKind {
            Image(systemName: kind == .questions ? "bubble.left.and.text.bubble.right" : "note.text")
                .font(.footnote)
                .foregroundStyle(kind == .questions ? adaptiveOvernightTint : Color.secondary)
                .fixedSize()
                .accessibilityLabel(kind == .questions ? "Needs input" : "Overnight note")
                #if os(macOS)
                .help(kind == .questions ? "Needs your answer for an overnight reply" : "Overnight note")
                #endif
        }
    }

    private var adaptiveOvernightTint: Color {
        #if os(macOS)
        Color(nsColor: .linkColor)
        #else
        DS.Palette.accent
        #endif
    }
}

private struct MailRowSnippetLine: View {
    let display: MailRowDisplay
    let mark: MailRowMark?
    let isWhatsApp: Bool

    var body: some View {
        if let mark {
            MailRowObservedSnippet(display: display, mark: mark, isWhatsApp: isWhatsApp)
        } else {
            MailRowSnippet.text(display)
                .font(.subheadline)
                .foregroundStyle(DS.Palette.quietText)
                .lineLimit(isWhatsApp ? 2 : 1)
        }
    }
}

private struct MailRowObservedSnippet: View {
    let display: MailRowDisplay
    @ObservedObject var mark: MailRowMark
    let isWhatsApp: Bool

    private var adaptiveOvernightTint: Color {
        #if os(macOS)
        Color(nsColor: .linkColor)
        #else
        DS.Palette.accent
        #endif
    }

    var body: some View {
        Group {
            if let kind = mark.overnightKind, !isWhatsApp {
                let prefix = kind == .questions
                    ? Text("Needs input").fontWeight(.medium).foregroundStyle(adaptiveOvernightTint)
                    : Text("Overnight note").foregroundStyle(Color.secondary)
                if let draft = display.draft {
                    let draftWord = display.isAIDraft
                        ? Text("AI draft").foregroundStyle(adaptiveOvernightTint)
                        : Text("Draft").foregroundStyle(DS.Palette.danger)
                    Text("\(draftWord) \u{00B7} \(prefix)")
                        .font(.subheadline)
                        .lineLimit(1)
                } else {
                    Text("\(prefix) \u{00B7} \(MailRowSnippet.text(display))")
                        .font(.subheadline)
                        .foregroundStyle(DS.Palette.quietText)
                        .lineLimit(1)
                }
            } else {
                MailRowSnippet.text(display)
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.quietText)
                    .lineLimit(isWhatsApp ? 2 : 1)
            }
        }
    }
}

#endif
