#if !BANANA_PUBLIC
import Combine
import SwiftUI

struct MailHeaderSyncStatus: View {
    let source: any MailSource
    let scope: MailScope
    var alignment: HorizontalAlignment = .trailing
    var titleFont: Font = .title3.weight(.bold)
    @State private var status: MailHeaderStatus?
    @State private var accounts: [MailAccount] = []
    @State private var showsDetails = false
    @State private var observation: MailObservation?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        MailTitleBaseline(font: titleFont)
            .frame(minWidth: 22, maxWidth: .infinity)
            .overlay(alignment: Alignment(horizontal: alignment, vertical: textSize.isAccessibilitySize ? .center : .firstTextBaseline)) {
                if let status {
                    if status.isInteractive {
                        Button {
                            showsDetails.toggle()
                        } label: {
                            interactiveLabel(for: status)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(status.title)
                        .accessibilityHint("Shows sync details and recovery actions")
                        .accessibilityIdentifier(MailID.syncProgress)
                        .help(status.title)
                        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
                            MailHeaderSyncStatusPopover(
                                source: source,
                                scope: scope,
                                status: status,
                                accounts: accounts,
                                isOnline: isOnline,
                                dismiss: { showsDetails = false }
                            )
                            .presentationCompactAdaptation(.popover)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            if !textSize.isAccessibilitySize {
                                Text(status.title).lineLimit(1)
                            }
                            Image(systemName: status.symbolName)
                        }
                        .font(.caption)
                        .foregroundStyle(DS.Palette.quietText)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(status.title)
                        .accessibilityIdentifier(MailID.syncProgress)
                        .help(status.title)
                    }
                }
            }
            .task(id: scope) {
                observation?.cancel()
                observation = source.observeAccounts { accounts in
                    update(accounts: accounts, isOnline: isOnline)
                }
            }
            .onDisappear {
                observation?.cancel()
                observation = nil
                showsDetails = false
            }
            .onReceive(NetworkMonitor.shared.$isOnline.removeDuplicates()) { online in
                if source.liveMailSource != nil { update(accounts: source.accounts, isOnline: online) }
            }
    }

    private var isOnline: Bool {
        source.liveMailSource != nil ? NetworkMonitor.shared.isOnline : source.status.value.isOnline
    }

    private func update(accounts: [MailAccount], isOnline: Bool) {
        if self.accounts != accounts { self.accounts = accounts }
        let next = MailHeaderStatus(accounts: accounts, scope: scope, isOnline: isOnline)
        if status != next { status = next }
        if next == nil || !(next?.isInteractive ?? false) {
            showsDetails = false
        }
    }

    private func interactiveLabel(for status: MailHeaderStatus) -> some View {
        let tint = foregroundColor(for: status)
        return ViewThatFits(in: .horizontal) {
            if !textSize.isAccessibilitySize {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: status.symbolName)
                    Text(status.title).lineLimit(1)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.hair)
                .background(tint.opacity(DS.Tint.soft), in: Capsule())
                .contentShape(Capsule())
            }
            Image(systemName: status.symbolName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
        }
    }

    private func foregroundColor(for status: MailHeaderStatus) -> Color {
        switch status.severity {
        case .error: DS.Palette.danger
        case .warning: DS.Palette.warning
        case .activity: DS.Palette.quietText
        }
    }
}

private struct MailHeaderSyncStatusPopover: View {
    let source: any MailSource
    let scope: MailScope
    let status: MailHeaderStatus
    let accounts: [MailAccount]
    let isOnline: Bool
    let dismiss: () -> Void
    @ObservedObject private var actions = MailAccountActions.shared
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    private var affected: [MailAccount] {
        MailHeaderStatus.affectedAccounts(from: accounts, scope: scope, isOnline: isOnline)
    }

    var body: some View {
        let live = source.liveMailSource
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: status.symbolName)
                    .foregroundStyle(status.severity == .error ? DS.Palette.danger : DS.Palette.warning)
                Text(status.title)
                    .font(.headline)
                    .lineLimit(2)
            }
            if !affected.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(affected, id: \.id) { account in
                        accountRow(account, live: live)
                    }
                }
            }
            if actions.failed {
                Text("Mail isn’t connected. Try Connect again.")
                    .font(.caption)
                    .foregroundStyle(DS.Palette.danger)
            }
            Divider()
            HStack(spacing: DS.Space.s) {
                if let live {
                    Button("Check mail") {
                        live.checkNow()
                        dismiss()
                    }
                    .buttonStyle(.secondarySmall)
                    .disabled(actions.busy)
                    .accessibilityIdentifier("mail.sync.checkNow")
                }
                Spacer(minLength: 0)
                Button("Settings") {
                    openMailSettings()
                }
                .buttonStyle(.inline)
                .accessibilityIdentifier("mail.sync.settings")
            }
        }
        .padding(DS.Space.l)
        .frame(minWidth: 260, idealWidth: 300, maxWidth: 340, alignment: .leading)
        .accessibilityIdentifier("mail.sync.popover")
    }

    private func accountRow(_ account: MailAccount, live: MailLiveSource?) -> some View {
        let action = MailAccountStatus.recoveryAction(for: account, isOnline: isOnline)
        return HStack(alignment: .top, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(account.id)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = MailAccountStatus.detail(account, isOnline: isOnline) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.Space.s)
            switch action {
            case .reconnect:
                if let live {
                    Button(account.state == .connected ? "Reconnect" : "Connect") {
                        MailAccountActions.shared.allow(account.id, source: live)
                    }
                    .buttonStyle(.primarySmall)
                    .disabled(actions.busy)
                    .accessibilityIdentifier("mail.sync.reconnect.\(account.id)")
                }
            case .retry:
                if let live {
                    Button("Retry") {
                        live.checkNow()
                        dismiss()
                    }
                    .buttonStyle(.secondarySmall)
                    .disabled(actions.busy)
                    .accessibilityIdentifier("mail.sync.retry.\(account.id)")
                }
            case .settings:
                Button("Settings") {
                    openMailSettings()
                }
                .buttonStyle(.secondarySmall)
                .accessibilityIdentifier("mail.sync.settings.\(account.id)")
            }
        }
    }

    private func openMailSettings() {
        dismiss()
        #if os(iOS)
        PageChrome.shared.showSettings = true
        #elseif os(macOS)
        openSettings()
        #endif
    }
}
struct MailTitleBaseline: View {
    let font: Font

    var body: some View {
        Text(verbatim: " ")
            .font(font)
            .fixedSize()
            .hidden()
            .frame(width: 0, height: 22)
            .accessibilityHidden(true)
    }
}
#endif
