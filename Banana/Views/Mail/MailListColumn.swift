#if !BANANA_PUBLIC
import SwiftUI

struct MailListColumn: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        VStack(spacing: 0) {
            if !bottomBarShell && !wideShell {
                MailSearchField(session: session, scope: scope)
            }
            MailListHeader(session: session, arrangement: arrangement, scope: scope)
            MailListHost(session: session, style: MailRowStyle(arrangement),
                         opensOnTap: arrangement.tapOpens)
                .id(scope)
                .accessibilityIdentifier(MailID.list)
                .overlay {
                    MailEmptyState(feed: session.feed, scope: scope, isSample: session.isSample) {
                        if case .search = scope.place { session.retrySearch() }
                        else { session.source.checkNow() }
                    }.id(scope)
                }
        }
    }
}

private struct MailListHeader: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var textSize
    #endif

    var body: some View {
        if !(bottomBarShell && arrangement.showsPane) { header }
    }

    private var header: some View {
        HStack(alignment: headerAlignment, spacing: DS.Space.s) {
            if case .search = scope.place {
                if wideShell {
                    MailSearchResultCount(feed: session.feed)
                } else {
                    MailSearchHeading(feed: session.feed, titleFont: titleFont) { title }
                }
                Spacer(minLength: 0)
                if bottomBarShell {
                    Button { session.show(.inbox) } label: {
                        Image(systemName: "xmark.circle.fill")
                            #if os(iOS)
                            .font(.system(size: 20))
                            #endif
                            .foregroundStyle(.secondary)
                            .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close search")
                    .accessibilityIdentifier("mail.search.close")
                }
            } else if wideShell {
                Spacer(minLength: 0)
            } else {
                title
                MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
            }
            Button { session.compose() } label: {
                Image(systemName: "square.and.pencil")
                    #if os(iOS)
                    .font(.system(size: 20))
                    #endif
                    .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("New message")
            .disabled(!session.allowsComposing)
            .accessibilityIdentifier(MailID.compose)
            .help("New message (C)")
            if arrangement.canShowPane {
                Button { session.togglePane() } label: {
                    Image(systemName: arrangement.showsPane ? "rectangle.righthalf.inset.filled" : "rectangle.split.2x1")
                        .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(arrangement.showsPane ? "Hide reading pane" : "Show reading pane")
                .accessibilityIdentifier(MailID.togglePane)
                .help(arrangement.showsPane ? "Hide the reading pane (\\)" : "Show the reading pane (\\)")
            }
        }
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.xs)
        #if os(iOS)
        .frame(minHeight: DS.Mail.header)
        .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { bounds in
            bottomBarShell ? [.mail: bounds] : [:]
        }
        #else
        .frame(height: DS.Mail.header)
        #endif
    }

    private var headerAlignment: VerticalAlignment {
        #if os(iOS)
        .center
        #else
        .firstTextBaseline
        #endif
    }

    @ViewBuilder private var title: some View {
        if arrangement.showsControl {
            Text(MailPlacesModel.title(of: scope)).font(titleFont).lineLimit(1)
        } else {
            MailPlaceTitleMenu(session: session, font: titleFont)
        }
    }

    private var titleFont: Font {
        #if os(iOS)
        if textSize.isAccessibilitySize { return .headline.weight(.bold) }
        #endif
        return bottomBarShell ? .title.weight(.bold) : .title3.weight(.semibold)
    }
}

struct MailSearchHeading<Title: View>: View {
    let feed: MailListFeed
    var titleFont: Font = .title3.weight(.bold)
    @ViewBuilder var title: Title
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                title
                MailSearchResultCount(feed: feed, reservesLine: true)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else {
            HStack(spacing: DS.Space.s) {
                title
                MailSearchResultCount(feed: feed, titleFont: titleFont)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

struct MailSearchResultCount: View {
    @ObservedObject var feed: MailListFeed
    var titleFont: Font?
    var reservesLine = false

    var body: some View {
        if feed.shown.hasDelivered {
            if let titleFont {
                label.hidden()
                    .overlay {
                        MailTitleBaseline(font: titleFont)
                            .overlay(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) {
                                label.fixedSize()
                            }
                    }
            } else {
                label
            }
        } else if reservesLine {
            Text(verbatim: " ").font(.subheadline).hidden().accessibilityHidden(true)
        }
    }

    private var label: some View {
        Text(MailToastText.number(feed.shown.total.value) + (feed.shown.total.isAtLeast ? "+" : ""))
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityIdentifier(MailID.listCount)
    }
}

private struct MailEmptyState: View {
    @ObservedObject var feed: MailListFeed
    let scope: MailScope
    let isSample: Bool
    var retry: () -> Void

    var body: some View {
        if case .search = scope.place {
            if !feed.shown.hasDelivered {
                ProgressView("Searching…")
            } else if feed.shown.remote == .failed {
                VStack { Text("Mail search couldn’t finish."); Button("Retry", action: retry) }
            } else if feed.shown.rows.isEmpty {
                switch feed.shown.remote {
                case .pending?:
                    ProgressView("Searching Gmail…")
                case .offline?:
                    VStack(spacing: DS.Space.xs) {
                        Text("No matches on this device")
                        Text("Gmail couldn’t be reached").font(.subheadline).foregroundStyle(.secondary)
                        Button("Retry", action: retry)
                    }
                    .accessibilityIdentifier(MailID.searchOffline)
                default:
                    ContentUnavailableView("No matches", systemImage: "magnifyingglass")
                }
            }
        } else if feed.shown.hasDelivered, feed.shown.rows.isEmpty, !isSample {
            if feed.shown.remote == .pending {
                ProgressView("Downloading mail…")
            } else if feed.shown.remote == .failed {
                VStack { Text("Mail couldn’t download."); Button("Retry", action: retry) }
            } else {
                ContentUnavailableView("No downloaded mail", systemImage: "tray",
                    description: Text("Connect Google and allow Mail above. Downloaded messages will appear here."))
            }
        } else if feed.shown.hasDelivered, feed.shown.rows.isEmpty {
            VStack(spacing: DS.Space.xs) {
                Image(systemName: "checkmark.circle")
                    .font(.largeTitle)
                    .foregroundStyle(DS.Palette.success)
                Text(scope.mailbox == .inbox ? "Inbox clear" : "Nothing in \(MailPlacesModel.title(of: scope))")
                    .font(.headline)
                if scope.mailbox == .inbox {
                    Text("Relaunch for a fresh sample mailbox.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

struct MailEditSearchButton: View {
    let expression: String

    var body: some View {
        Section {
            Button { ShellSearch.shared.edit(mailSearch: expression) } label: {
                Label("Edit search", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("mail.search.edit")
        }
    }
}

private struct MailSearchField: View {
    let session: MailSession
    let scope: MailScope
    @State private var filter = LiveFilter(scope: "mail")
    @State private var returnScope: MailScope?
    private static var typed: String? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--mail-search-typed"), arguments.indices.contains(index + 1) { return arguments[index + 1] }
        #endif
        return nil
    }

    var body: some View {
        LiveFilterSearch(scope: "mail", filter: $filter, typed: Self.typed)
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
            .onChange(of: filter) { _, value in
                if value.isEmpty {
                    if case .search = scope.place { session.switchTo(returnScope ?? MailSession.inbox) }
                } else {
                    if case .search = scope.place {} else { returnScope = scope }
                    session.switchTo(MailScope(place: .search(value.searchExpression), filters: scope.filters, account: scope.account))
                }
            }
            .onChange(of: scope, initial: true) { _, value in
                if case .search(let expression) = value.place {
                    let next = LiveFilter.fromSearchExpression(expression, scope: "mail") ?? LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: expression)])
                    if filter != next { filter = next }
                } else if !filter.isEmpty { filter = LiveFilter(scope: "mail") }
            }
    }
}

#endif
