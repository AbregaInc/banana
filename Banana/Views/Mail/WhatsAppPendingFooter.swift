#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct WhatsAppPendingFooter: View {
    let pending: WhatsAppPendingMessage
    let onRetry: () -> Void
    let onCheck: () -> Void
    let onDismiss: () -> Void
    @State private var showSpinner = false

    private var dismissButton: some View {
        Button("Dismiss", action: onDismiss)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(pending.createdAt.formatted(date: .omitted, time: .shortened))
                .font(.caption2)
                .foregroundStyle(.secondary)
            switch pending.status {
            case .sending:
                if showSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Sending")
                }
            case .sent:
                if let warning = pending.errorMessage {
                    Text(warning).font(.caption2)
                    dismissButton
                }
            case .failed, .unconfirmed:
                Image(systemName: pending.canRetry ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(pending.canRetry ? Color.red : .orange)
                    .accessibilityHidden(true)
                Text(pending.canRetry ? (pending.errorMessage ?? "Not sent") : "Unconfirmed")
                    .font(.caption2)
                if pending.canRetry {
                    Button("Retry", action: onRetry)
                } else {
                    Button("Check", action: onCheck)
                }
                dismissButton
            }
        }
        .font(.caption2.weight(.semibold))
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
        .task(id: pending.status) {
            showSpinner = false
            guard pending.status == .sending else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if pending.status == .sending { showSpinner = true }
        }
    }
}

struct WhatsAppReactionProgress: View {
    let pending: WhatsAppPendingReaction
    @State private var showSpinner = false

    static func spoken(_ pending: WhatsAppPendingReaction) -> String {
        switch pending.status {
        case .sending: "Sending"
        case .sent: pending.isQueued ? "Queued for Mac" : ""
        case .failed, .unconfirmed: "Not sent"
        }
    }

    var body: some View {
        Group {
            switch pending.status {
            case .sending:
                if showSpinner { ProgressView().controlSize(.mini) }
            case .sent:
                if pending.isQueued { Image(systemName: "clock").foregroundStyle(.secondary) }
            case .failed, .unconfirmed:
                EmptyView()
            }
        }
        .font(.caption2)
        .accessibilityHidden(true)
        .task(id: pending.status) {
            showSpinner = false
            guard pending.status == .sending else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if pending.status == .sending { showSpinner = true }
        }
    }
}

struct WhatsAppReactionFooter: View {
    let pending: WhatsAppPendingReaction
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(pending.emoji.isEmpty ? "Reaction not removed" : "\(pending.emoji) not sent")
            Button("Retry", action: onRetry)
                .accessibilityIdentifier("whatsapp.reaction.retry")
            Button("Dismiss", action: onDismiss)
                .foregroundStyle(.secondary)
        }
        .font(.caption2.weight(.semibold))
        .help(pending.errorMessage ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityHint(pending.errorMessage ?? "")
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}
#endif
