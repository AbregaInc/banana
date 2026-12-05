import SwiftUI

extension DS.Palette {
    static var page: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    static var card: Color {
        #if os(macOS)
        Color.primary.opacity(DS.Tint.wash)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }
}

typealias PrimaryCapsuleButtonStyle = AppButtonStyle

extension AppButtonStyle {
    init(fill: Color = DS.Palette.accent, label: Color = DS.Palette.onAccent, outline: Color? = nil,
         cornerRadius: CGFloat? = nil) {
        self.init(kind: .primary, size: .page, fill: fill, label: label, outline: outline, cornerRadius: cornerRadius)
    }
}

extension PrimitiveButtonStyle where Self == AppButtonStyle {
    static var primaryCapsule: AppButtonStyle { .primaryPage }
}

struct OnePage<Content: View, Actions: View>: View {
    var progress: Double?
    var onBack: (() -> Void)?
    var centred = false
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        if centred { centredBody } else { pinnedBody }
    }

    private var centredBody: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: DS.Space.xxl) {
                    VStack(alignment: .leading, spacing: DS.Space.xl) {
                        content
                    }
                    .frame(maxWidth: DS.Page.readingWidth, alignment: .leading)
                    VStack(spacing: DS.Space.xs) {
                        actions
                    }
                    .frame(maxWidth: DS.Page.readingWidth)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(DS.Space.xl)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(DS.Palette.page)
    }

    private var pinnedBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                content
            }
            .frame(maxWidth: DS.Page.readingWidth, alignment: .leading)
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.l)
            .padding(.bottom, DS.Space.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: DS.Space.xs) {
                actions
            }
            .frame(maxWidth: DS.Page.readingWidth)
            .padding(.horizontal, DS.Space.xl)
            .padding(.top, DS.Space.m)
            .padding(.bottom, DS.Space.s)
            .frame(maxWidth: .infinity)
            .background(DS.Palette.page)
        }
        .background(DS.Palette.page)
    }

    @ViewBuilder private var header: some View {
        if progress != nil || onBack != nil {
            HStack(spacing: DS.Space.s) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                            .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                }
                if let progress {
                    ProgressView(value: progress)
                        .tint(DS.Palette.accent)
                        .accessibilityLabel("Setup progress")
                    if onBack != nil { Color.clear.frame(width: DS.Row.minHeight, height: DS.Row.minHeight) }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: DS.Page.readingWidth)
            .padding(.horizontal, DS.Space.xl - (DS.Row.minHeight - 12) / 2)
            .frame(maxWidth: .infinity)
            .background(DS.Palette.page)
        }
    }
}

struct BrandMark: View {
    var size: CGFloat = DS.Page.brandMark

    var body: some View {
        Image("BrandMark")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: size * 0.12, y: size * 0.06)
            .accessibilityHidden(true)
    }
}

extension View {
    func pageTitle() -> some View {
        multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

struct Reason: Identifiable {
    let symbol: String
    let text: String
    var tint: Color = DS.Palette.accent
    var glyph: Color?

    var id: String { text }
}

struct ReasonCard: View {
    let reasons: [Reason]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(reasons.enumerated()), id: \.element.id) { index, reason in
                if index > 0 { Divider().padding(.leading, DS.Row.iconTile + DS.Space.m) }
                HStack(spacing: DS.Space.m) {
                    IconTile(systemImage: reason.symbol, tint: reason.tint, glyph: reason.glyph)
                    Text(reason.text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, DS.Space.s)
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs)
        .dsCard()
    }
}

struct GoogleButton: View {
    var working = false
    var cornerRadius: CGFloat? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.m) {
                if working {
                    ProgressView().controlSize(.small)
                } else {
                    Image("GoogleG").resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                }
                Text(working ? "Opening Google\u{2026}" : "Continue with Google")
            }
        }
        .buttonStyle(PrimaryCapsuleButtonStyle(
            fill: scheme == .dark ? Color(red: 0.075, green: 0.075, blue: 0.078) : .white,
            label: scheme == .dark ? Color(red: 0.89, green: 0.89, blue: 0.89) : Color(red: 0.12, green: 0.12, blue: 0.12),
            outline: scheme == .dark ? Color(red: 0.56, green: 0.57, blue: 0.56) : Color(red: 0.455, green: 0.467, blue: 0.459),
            cornerRadius: cornerRadius))
        .disabled(working)
        .accessibilityIdentifier("google.continue")
    }
}
