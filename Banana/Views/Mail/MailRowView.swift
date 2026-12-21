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
            case .oneLine: MailOneLineRow(display: display, conversationID: id)
            case .threeLine: MailThreeLineRow(display: display, conversationID: id)
            }
        }
        .frame(height: height, alignment: .top)
        .background { MailRowCursor(mark: mark) }
        .overlay(alignment: .bottom) {
            DS.Palette.separator.frame(height: 1).padding(.leading, DS.Mail.gutter)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(MailID.row(id.thread))
    }
}

struct MailRowCursor: View {
    @ObservedObject var mark: MailRowMark

    var body: some View {
        if mark.hasCursor {
            RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                .fill(DS.Palette.selection)
                .padding(.horizontal, DS.Space.xs)
        }
    }
}

private struct MailOneLineRow: View {
    let display: MailRowDisplay
    var conversationID: MailConversationID? = nil

    private var isWhatsApp: Bool { conversationID?.isWhatsApp == true }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            MailUnreadDot(isUnread: display.isUnread)
            HStack(spacing: DS.Space.xs) {
                if let face = display.face {
                    MailRowFace(face: face, size: DS.Mail.faceInline, conversationID: conversationID)
                        .overlay(alignment: .bottomTrailing) {
                            if isWhatsApp {
                                Image(systemName: "bubble.left.fill")
                                    .font(.system(size: DS.Mail.faceInline * 0.42))
                                    .foregroundStyle(DS.Palette.success)
                                    .padding(1)
                                    .background(.background, in: Circle())
                            }
                        }
                        .padding(.trailing, DS.Space.xs)
                }
                Text(display.who)
                    .fontWeight(display.isUnread ? .semibold : .regular)
                    .lineLimit(1)
                if let count = display.count {
                    Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(width: DS.Mail.senderColumn)
            (isWhatsApp
             ? MailRowSnippet.text(display).foregroundStyle(.secondary)
             : Text("\(subject)  \(MailRowSnippet.text(display).foregroundStyle(.secondary))"))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            MailGlyphs(display: display)
            Text(display.date)
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: DS.Mail.dateColumn, alignment: .trailing)
        }
        .padding(.trailing, DS.Space.m)
        .frame(maxHeight: .infinity)
    }

    private var subject: Text {
        Text(display.subject)
            .fontWeight(display.isUnread ? .semibold : .regular)
            .foregroundStyle(display.subjectIsPlaceholder ? .secondary : .primary)
    }
}

struct MailThreeLineRow: View {
    let display: MailRowDisplay
    var conversationID: MailConversationID? = nil

    private var isWhatsApp: Bool { conversationID?.isWhatsApp == true }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            MailUnreadDot(isUnread: display.isUnread)
                .frame(height: DS.Mail.face)
            if let face = display.face {
                avatar(face)
                    .padding(.trailing, DS.Space.m)
            }
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    Text(display.who)
                        .font(.callout.weight(display.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if let count = display.count {
                        Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    Text(display.date).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                if !display.subject.isEmpty || display.hasAttachment || display.isInvitation || display.isStarred {
                    HStack(spacing: DS.Space.s) {
                        Text(display.subject)
                            .font(.subheadline.weight(display.isUnread ? .medium : .regular))
                            .foregroundStyle(display.subjectIsPlaceholder ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        MailGlyphs(display: display)
                    }
                }
                MailRowSnippet.text(display)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(isWhatsApp ? 2 : 1)
            }
            .padding(.trailing, DS.Space.l)
        }
        .padding(.top, DS.Space.s)
    }

    private func avatar(_ face: MailFace) -> some View {
        MailRowFace(face: face, size: DS.Mail.face, conversationID: conversationID)
            .overlay(alignment: .bottomTrailing) {
                if isWhatsApp {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: DS.Mail.face / 3))
                        .foregroundStyle(DS.Palette.success)
                        .padding(2)
                        .background(.background, in: Circle())
                }
            }
    }
}

private struct MailRowFace: View {
    let face: MailFace
    let size: CGFloat
    let conversationID: MailConversationID?

    var body: some View {
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if let jid = conversationID?.whatsAppChatJID {
            MobileWhatsAppPortrait(jid: jid, size: size) { MailFaceView(face: face, size: size) }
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
    }
}

private struct MailGlyphs: View {
    let display: MailRowDisplay

    var body: some View {
        HStack(spacing: 0) {
            slot("paperclip", on: display.hasAttachment)
            slot("calendar", on: display.isInvitation)
            slot("star.fill", on: display.isStarred, tint: DS.Mail.star)
        }
    }

    private func slot(_ symbol: String, on: Bool, tint: Color = .secondary) -> some View {
        ZStack {
            if on { Image(systemName: symbol).font(.footnote).foregroundStyle(tint) }
        }
        .frame(width: DS.Mail.glyphSlot)
    }
}

#endif
