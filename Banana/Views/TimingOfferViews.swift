import SwiftUI

struct TimingOfferCard: View {
    var symbol: String
    var text: String
    var hint: String? = nil
    var accept: String
    var decline: String
    var boxed = true
    var identifier: String
    var onAccept: () -> Void
    var onDecline: () -> Void

    var body: some View {
        PromptCard(symbol: symbol, title: text, id: identifier, boxed: boxed,
                   dismissLabel: decline, onDismiss: onDecline) {
            Button(accept, action: onAccept)
                .buttonStyle(.primary)
                .accessibilityIdentifier(identifier + ".accept")
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint(hint ?? "")
        .accessibilityIdentifier(identifier)
    }
}

#if BANANA_MODULE_FOOD
struct TakenTimingOffers: View {
    @ObservedObject private var store = AnchorSuggestionStore.shared
    var inList = false

    var body: some View {
        if !store.moves.isEmpty || !store.taken.isEmpty {
            if inList {
                Section { rows }
            } else {
                VStack(spacing: DS.Space.s) { rows }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(store.moves) { offer in
            TimingOfferCard(symbol: ReminderToTaken.kind(offer.title).symbol, text: offer.sentence,
                            accept: "Move", decline: "Not now", boxed: !inList, identifier: "taken.moveOffer",
                            onAccept: { store.move(offer) }, onDecline: { store.notNow(offer) })
                .listRowBackground(inList ? rowWash : nil)
        }
        ForEach(store.taken) { suggestion in
            TimingOfferCard(symbol: "arrow.turn.down.right", text: suggestion.question, hint: suggestion.sentence,
                            accept: "Make it so", decline: "No", boxed: !inList, identifier: "taken.anchorOffer",
                            onAccept: { store.accept(suggestion) }, onDecline: { store.decline(suggestion) })
                .listRowBackground(inList ? rowWash : nil)
        }
    }

    private var rowWash: some View {
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)
            DS.Palette.accent.opacity(DS.Tint.subtle)
        }
    }
}
#endif

struct ReminderTimingOffers: View {
    @ObservedObject private var store = AnchorSuggestionStore.shared

    var body: some View {
        if !store.reminders.isEmpty {
            VStack(spacing: DS.Space.s) {
                ForEach(store.reminders) { suggestion in
                    TimingOfferCard(symbol: "arrow.turn.down.right", text: suggestion.question, hint: suggestion.sentence,
                                    accept: "Make it so", decline: "No", identifier: "plan.anchorOffer",
                                    onAccept: { store.accept(suggestion) }, onDecline: { store.decline(suggestion) })
                        .padding(.horizontal, DS.Space.m)
                }
            }
        }
    }
}
