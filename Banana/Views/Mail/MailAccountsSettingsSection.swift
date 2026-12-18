#if !BANANA_PUBLIC
import SwiftUI

struct MailAccountsSettingsSection: View {
    @ObservedObject private var application = MailApplication.shared

    var body: some View {
        if let session = application.session {
            MailAccountsSettingsRows(source: session.source)
                .id(ObjectIdentifier(session))
        }
    }
}

@MainActor final class MailAccountsFeed: ObservableObject {
    @Published private(set) var accounts: [MailAccount] = []
    private var observation: MailObservation?

    init(source: any MailSource) {
        observation = source.observeAccounts { [weak self] accounts in
            if self?.accounts != accounts { self?.accounts = accounts }
        }
    }

    deinit { observation?.cancel() }
}

private struct MailAccountsSettingsRows: View {
    let source: any MailSource
    @StateObject private var feed: MailAccountsFeed
    @ObservedObject private var actions = MailAccountActions.shared
    @ObservedObject private var backfill = MessagesBackfill.shared
    @ObservedObject private var network = NetworkMonitor.shared

    init(source: any MailSource) {
        self.source = source
        _feed = StateObject(wrappedValue: MailAccountsFeed(source: source))
    }

    var body: some View {
        let live = source.liveMailSource
        let isOnline = live != nil ? network.isOnline : source.status.value.isOnline
        Section("Email accounts") {
            ForEach(feed.accounts, id: \.id) { account in
                HStack(spacing: DS.Space.m) {
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(account.id).lineLimit(1).truncationMode(.middle)
                        if account.state == .connected {
                            Group {
                                Text(MailAccountStatus.checked(account))
                                if let detail = MailAccountStatus.detail(account, isOnline: isOnline) { Text(detail) }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if account.state != .connected, let live {
                        Button("Connect") { MailAccountActions.shared.allow(account.id, source: live) }
                            .buttonStyle(.secondary)
                            .disabled(actions.busy)
                    }
                }
                .accessibilityIdentifier("settings.mail.account")
            }
            if let line = backfill.line {
                LabeledContent("WhatsApp history", value: line)
            }
            if actions.failed {
                Text("Mail isn’t connected. Try Connect again.").font(.caption).foregroundStyle(.secondary)
            }
            if let live {
                Button("Check mail") { live.checkNow() }
                    .accessibilityIdentifier("settings.mail.check")
                Button("Add Google account") { MailAccountActions.shared.add(source: live) }
                    .disabled(actions.busy)
            }
        }
    }
}
#endif
