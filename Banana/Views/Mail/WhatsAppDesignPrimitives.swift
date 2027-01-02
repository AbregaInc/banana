#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

enum WhatsAppTheme {
    static let macOuterRadius: CGFloat = 16
    static let mobileOuterRadius: CGFloat = 18
    static let runInnerRadius: CGFloat = 5
    static let tailCornerRadius: CGFloat = 4
    static let runSpacing: CGFloat = 2
    static let turnSpacing: CGFloat = 10
    static let macMaxBubbleWidth: CGFloat = 460
    static let mobileMaxBubbleWidth: CGFloat = 480
    static let regularReadableWidth: CGFloat = 740

    static func outgoingFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.0, green: 0.361, blue: 0.294)
            : Color(red: 0.851, green: 0.992, blue: 0.827)
    }

    static func incomingFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.145, green: 0.165, blue: 0.180)
            : Color(red: 0.945, green: 0.949, blue: 0.957)
    }

    static func outgoingPrimaryInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 0.067, green: 0.106, blue: 0.129)
    }

    static func outgoingMetaInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.76) : Color(red: 0.275, green: 0.388, blue: 0.333)
    }

    static func incomingMetaInk(_ scheme: ColorScheme) -> Color {
        DS.Palette.quietText
    }

    static func readCheckColor(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.325, green: 0.741, blue: 0.922)
            : Color(red: 0.008, green: 0.494, blue: 0.710)
    }

    static func sendButtonFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.0, green: 0.659, blue: 0.518)
            : Color(red: 0.0, green: 0.502, blue: 0.412)
    }

    static func quoteFill(fromMe: Bool, scheme: ColorScheme) -> Color {
        if fromMe {
            return scheme == .dark ? Color.black.opacity(0.24) : Color.black.opacity(0.06)
        }
        return scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    static func quoteAccent(fromMe: Bool, key: String, scheme: ColorScheme) -> Color {
        if fromMe {
            return scheme == .dark
                ? Color(red: 0.325, green: 0.863, blue: 0.569)
                : Color(red: 0.0, green: 0.502, blue: 0.412)
        }
        return key.isEmpty ? DS.Palette.link : senderColor(for: key, scheme: scheme)
    }

    static func composerSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color(red: 0.972, green: 0.976, blue: 0.980)
    }

    static func composerBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    }

    static func pillSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
    }

    static func unreadPillFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.0, green: 0.361, blue: 0.294).opacity(0.55)
            : Color(red: 0.851, green: 0.992, blue: 0.827)
    }

    static func unreadPillInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.659, green: 0.957, blue: 0.816)
            : Color(red: 0.047, green: 0.353, blue: 0.275)
    }

    static func senderColor(for key: String, scheme: ColorScheme) -> Color {
        let lightPalette: [(Double, Double, Double)] = [
            (0.00, 0.46, 0.44),
            (0.16, 0.36, 0.78),
            (0.47, 0.25, 0.72),
            (0.68, 0.18, 0.45),
            (0.74, 0.24, 0.16),
            (0.60, 0.38, 0.04),
            (0.11, 0.48, 0.24),
            (0.18, 0.42, 0.56),
        ]
        let darkPalette: [(Double, Double, Double)] = [
            (0.32, 0.84, 0.78),
            (0.52, 0.74, 1.00),
            (0.76, 0.62, 1.00),
            (1.00, 0.55, 0.76),
            (1.00, 0.60, 0.50),
            (0.98, 0.78, 0.42),
            (0.46, 0.86, 0.58),
            (0.54, 0.80, 0.92),
        ]
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let palette = scheme == .dark ? darkPalette : lightPalette
        let (r, g, b) = palette[Int(hash % UInt64(palette.count))]
        return Color(red: r, green: g, blue: b)
    }

    static func bubbleShape(
        fromMe: Bool,
        startsRun: Bool,
        endsRun: Bool,
        outerRadius: CGFloat
    ) -> UnevenRoundedRectangle {
        let topSpeaker = startsRun ? outerRadius : runInnerRadius
        let bottomSpeaker = endsRun ? tailCornerRadius : runInnerRadius
        let radii = RectangleCornerRadii(
            topLeading: fromMe ? outerRadius : topSpeaker,
            bottomLeading: fromMe ? outerRadius : bottomSpeaker,
            bottomTrailing: fromMe ? bottomSpeaker : outerRadius,
            topTrailing: fromMe ? topSpeaker : outerRadius
        )
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
    }

    static func relativeDayLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)),
           date >= weekAgo && date < now {
            return date.formatted(.dateTime.weekday(.wide))
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

struct WhatsAppCheckmarkShape: Shape {
    let double: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let h = rect.height
        let w = rect.width
        func addCheck(offsetX: CGFloat) {
            path.move(to: CGPoint(x: offsetX + w * 0.06, y: h * 0.56))
            path.addLine(to: CGPoint(x: offsetX + w * 0.28, y: h * 0.80))
            path.addLine(to: CGPoint(x: offsetX + w * 0.66, y: h * 0.20))
        }
        if double {
            addCheck(offsetX: 0)
            path.move(to: CGPoint(x: w * 0.44, y: h * 0.62))
            path.addLine(to: CGPoint(x: w * 0.54, y: h * 0.80))
            path.addLine(to: CGPoint(x: w * 0.94, y: h * 0.20))
        } else {
            addCheck(offsetX: w * 0.14)
        }
        return path
    }
}

enum WhatsAppDeliveryVisual: Equatable {
    case none
    case sending
    case sent
    case delivered
    case read

    init(message: WhatsAppText) {
        guard message.FromMe, !message.Revoked else {
            self = .none
            return
        }
        if (message.ReadBy ?? 0) > 0 {
            self = .read
        } else if (message.DeliveredTo ?? 0) > 0 {
            self = .delivered
        } else {
            self = .sent
        }
    }
}

struct WhatsAppBubbleMeta: View {
    let timestamp: Date?
    let edited: Bool
    let delivery: WhatsAppDeliveryVisual
    let receiptSpoken: String?
    let fromMe: Bool
    var overMedia = false
    var showsSendingProgress = false
    @Environment(\.colorScheme) private var colorScheme

    private var foreground: Color {
        if overMedia { return Color.white.opacity(0.92) }
        return fromMe ? WhatsAppTheme.outgoingMetaInk(colorScheme) : WhatsAppTheme.incomingMetaInk(colorScheme)
    }

    private var checkForeground: Color {
        if delivery == .read {
            return overMedia ? Color(red: 0.45, green: 0.82, blue: 1.0) : WhatsAppTheme.readCheckColor(colorScheme)
        }
        return foreground
    }

    var body: some View {
        let content = HStack(spacing: 3) {
            if edited {
                Text("Edited")
            }
            if let timestamp {
                Text(timestamp, format: .dateTime.hour().minute())
                    .monospacedDigit()
            }
            switch delivery {
            case .none:
                EmptyView()
            case .sending:
                if showsSendingProgress {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(foreground)
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 10, weight: .medium))
                }
            case .sent:
                WhatsAppCheckmarkShape(double: false)
                    .stroke(checkForeground, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 11, height: 9)
            case .delivered, .read:
                WhatsAppCheckmarkShape(double: true)
                    .stroke(checkForeground, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 14, height: 9)
            }
        }
        .font(.caption2)
        .foregroundStyle(foreground)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)

        if overMedia {
            content
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.52), in: Capsule())
        } else {
            content
        }
    }

    var spokenLabel: String {
        var parts: [String] = []
        if let timestamp { parts.append(timestamp.formatted(date: .omitted, time: .shortened)) }
        if edited { parts.append("Edited") }
        if let receiptSpoken, !receiptSpoken.isEmpty {
            parts.append(receiptSpoken)
        } else if delivery == .sent {
            parts.append("Sent")
        } else if delivery == .sending {
            parts.append("Sending")
        }
        return parts.joined(separator: ", ")
    }

    static func inlineReserve(timestamp: Date?, edited: Bool, delivery: WhatsAppDeliveryVisual) -> String {
        var units = 0
        if edited { units += 6 }
        if timestamp != nil { units += 8 }
        if delivery != .none { units += 3 }
        guard units > 0 else { return "" }
        return String(repeating: "\u{00A0}", count: units + 2)
    }
}

struct WhatsAppDayHeader: View {
    let date: Date
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(WhatsAppTheme.relativeDayLabel(for: date))
            .font(.caption.weight(.semibold))
            .foregroundStyle(DS.Palette.quietText)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(WhatsAppTheme.pillSurface(colorScheme), in: Capsule())
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

struct WhatsAppSystemNoticePill: View {
    let text: String
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(text)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DS.Palette.link)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(WhatsAppTheme.pillSurface(colorScheme), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(WhatsAppTheme.pillSurface(colorScheme), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

struct WhatsAppDeletedMessageLabel: View {
    let fromMe: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "nosign")
                .font(.caption)
            Text("Message deleted")
                .italic()
        }
        .foregroundStyle(fromMe ? WhatsAppTheme.outgoingMetaInk(colorScheme) : DS.Palette.quietText)
    }
}

struct WhatsAppScrollToLatestButton: View {
    var unreadCount: Int = 0
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .top) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #else
                    .frame(width: 34, height: 34)
                    #endif
                    .background(.regularMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(WhatsAppTheme.composerBorder(colorScheme), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 6, y: 2)
                if unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : String(unreadCount))
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(WhatsAppTheme.sendButtonFill(colorScheme), in: Capsule())
                        .offset(y: -10)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unreadCount > 0 ? "Jump to \(unreadCount) new messages" : "Jump to latest")
        .accessibilityIdentifier("whatsapp.jumpToLatest")
    }
}

struct WhatsAppQuoteCard: View {
    let author: String?
    let excerpt: String
    let fromMe: Bool
    let accentKey: String
    var formattedExcerpt: AttributedString? = nil
    var fillsWidth = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = WhatsAppTheme.quoteAccent(fromMe: fromMe, key: accentKey, scheme: colorScheme)
        HStack(spacing: 8) {
            Capsule()
                .fill(accent)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let author, !author.isEmpty {
                    Text(author)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                }
                Group {
                    if let formattedExcerpt {
                        Text(formattedExcerpt)
                    } else {
                        Text(excerpt)
                    }
                }
                .font(.caption)
                .foregroundStyle(fromMe ? WhatsAppTheme.outgoingMetaInk(colorScheme) : DS.Palette.quietText)
                .lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        .background(
            WhatsAppTheme.quoteFill(fromMe: fromMe, scheme: colorScheme),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}
#endif
