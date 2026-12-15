#if !BANANA_PUBLIC
import SwiftUI

@MainActor final class MessagesBackfill: ObservableObject {
    static let shared = MessagesBackfill()
    @Published var line: String? = MessagesBackfill.pictured

    #if DEBUG
    private static let pictured: String? = ProcessInfo.processInfo.arguments.contains("--messages-backfilling")
        ? "Backfilling, about 4 min left" : nil
    #else
    private static let pictured: String? = nil
    #endif
}

struct MailListStatusRow: View {
    @ObservedObject var feed: MailListFeed
    @ObservedObject var backfill = MessagesBackfill.shared
    var retry: () -> Void

    var body: some View {
        Group {
            switch feed.shown.paging {
            case .hidden where feed.shown.remote == .offline, .end where feed.shown.remote == .offline:
                HStack(spacing: DS.Space.s) {
                    Text("Gmail couldn’t be reached").foregroundStyle(.secondary)
                    retryButton
                }
                .font(.footnote)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(MailID.searchOffline)
            case .hidden:
                Color.clear
                    .accessibilityHidden(true)
            case .loading:
                ProgressView()
                    .accessibilityLabel("Loading more mail")
            case .end:
                let line = feed.shown.remote == nil ? backfill.line : nil
                Text(line ?? "No more")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(line ?? "No more mail")
            case .failed:
                HStack(spacing: DS.Space.s) {
                    Text("Couldn’t load").foregroundStyle(.secondary)
                    retryButton
                }
                .font(.footnote)
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, maxHeight: DS.Row.minHeight)
        .accessibilityIdentifier(MailID.listStatus)
        .onAppear { recordStatus() }
        .onChange(of: feed.shown.paging) { _, _ in recordStatus() }
    }

    private var retryButton: some View {
        Button(action: retry) {
            Text("Retry")
                .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(MailID.listRetry)
    }

    private func recordStatus() {
        let state: String
        switch feed.shown.paging {
        case .hidden: state = "idle"
        case .loading: state = "loading"
        case .end: state = "end"
        case .failed: state = "failed"
        }
        PlaybackDiagnostics.shared.log("mail footer",
            "state=\(state) more=\(feed.shown.hasMore ? 1 : 0) remotePending=\(feed.shown.remote == .pending ? 1 : 0)")
    }
}

#endif
