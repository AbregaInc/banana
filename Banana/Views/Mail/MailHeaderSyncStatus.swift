#if !BANANA_PUBLIC
import Combine
import SwiftUI

struct MailHeaderSyncStatus: View {
    let source: any MailSource
    let scope: MailScope
    var alignment: HorizontalAlignment = .trailing
    var titleFont: Font = .title3.weight(.bold)
    @State private var status: MailHeaderStatus?
    @State private var observation: MailObservation?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        MailTitleBaseline(font: titleFont)
            .frame(minWidth: 22, maxWidth: .infinity)
            .overlay(alignment: Alignment(horizontal: alignment, vertical: textSize.isAccessibilitySize ? .center : .firstTextBaseline)) {
                if let status {
                    ViewThatFits(in: .horizontal) {
                        if !textSize.isAccessibilitySize {
                            Text(status.title).lineLimit(1)
                        }
                        Image(systemName: symbol(for: status))
                    }
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status.title)
                    .accessibilityIdentifier(MailID.syncProgress)
                    .help(status.title)
                }
            }
            .task(id: scope) {
                observation?.cancel()
                observation = source.observeAccounts { accounts in
                    update(accounts: accounts, isOnline: isOnline)
                }
            }
            .onDisappear { observation?.cancel(); observation = nil }
            .onReceive(NetworkMonitor.shared.$isOnline.removeDuplicates()) { online in
                if source.liveMailSource != nil { update(accounts: source.accounts, isOnline: online) }
            }
    }

    private var isOnline: Bool {
        source.liveMailSource != nil ? NetworkMonitor.shared.isOnline : source.status.value.isOnline
    }

    private func update(accounts: [MailAccount], isOnline: Bool) {
        let next = MailHeaderStatus(accounts: accounts, scope: scope, isOnline: isOnline)
        if status != next { status = next }
    }

    private func symbol(for status: MailHeaderStatus) -> String {
        switch status {
        case .checking: "arrow.clockwise"
        case .offline: "wifi.slash"
        case .unavailable: "exclamationmark.circle"
        }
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
