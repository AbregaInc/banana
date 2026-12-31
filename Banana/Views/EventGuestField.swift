import SwiftUI

struct EventGuestField: View {
    @Binding var query: String
    @Binding var people: [GuestPerson]
    let excludedEmails: Set<String>
    var identifier = "event"
    var validateAddress: ((String) -> Bool)? = nil
    let onSelect: (GuestPerson, String) -> Void
    @State private var requestedContacts = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var suggestions: [GuestPerson] {
        guard !trimmedQuery.isEmpty else { return [] }
        return GuestDirectory.suggestions(
            for: trimmedQuery,
            in: people,
            excluding: excludedEmails,
            picks: GuestPicks.picks(for: trimmedQuery)
        )
    }

    var body: some View {
        #if os(macOS)
        ZStack(alignment: .leading) {
            if query.isEmpty {
                Text("Add a guest \u{2014} name or email")
                    .foregroundStyle(DS.Palette.quietText)
                    .allowsHitTesting(false)
            }
            TextField("Guest", text: $query)
                .labelsHidden()
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .onSubmit(addTypedGuest)
                .onChange(of: query) { _, value in
                    loadContactsIfNeeded(for: value)
                }
                .accessibilityIdentifier("\(identifier).guestField")
        }
        #else
        TextField("Guest", text: $query, prompt: Text("Add a guest \u{2014} name or email"))
            .labelsHidden()
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            .autocorrectionDisabled()
            .onSubmit(addTypedGuest)
            .onChange(of: query) { _, value in
                loadContactsIfNeeded(for: value)
            }
            .accessibilityIdentifier("\(identifier).guestField")
        #endif
        if !trimmedQuery.isEmpty {
            Text("Press Return to add")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("event.guestPending")
        }
        ForEach(suggestions) { person in
            Button {
                let typed = query
                onSelect(person, typed)
                query = ""
            } label: {
                HStack(spacing: DS.Space.s) {
                    GuestAvatar(person: person)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(person.displayName).foregroundStyle(.primary)
                        Text(person.email)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                #if os(iOS)
                .frame(minHeight: DS.Row.minHeight)
                #else
                .padding(.vertical, 3)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("\(identifier).guest.suggestion")
        }
    }

    private func loadContactsIfNeeded(for value: String) {
        guard !value.isEmpty, !requestedContacts, people.isEmpty || !GuestSources.contactsAllowed else { return }
        requestedContacts = true
        Task {
            _ = await GuestSources.requestContactsIfNeeded()
            people = await GuestSources.people()
        }
    }

    private func addTypedGuest() {
        guard !trimmedQuery.isEmpty else { return }
        let picks = GuestPicks.picks(for: trimmedQuery)
        guard let person = GuestDirectory.typedGuest(
            for: trimmedQuery,
            in: people,
            excluding: excludedEmails,
            picks: picks,
            validateAddress: validateAddress
        ) else { return }
        onSelect(person, trimmedQuery)
        query = ""
    }
}

struct GuestAvatar: View {
    let person: GuestPerson

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Color.primary.opacity(DS.Tint.soft))
                .frame(width: 30, height: 30)
                .overlay { Text(String(person.displayName.prefix(1)).uppercased()).font(.footnote.weight(.semibold)) }
            if person.isFavorite {
                Image(systemName: "star.fill")
                    .font(DS.Typeface.small(.bold))
                    .foregroundStyle(DS.Palette.accent)
                    .offset(x: 2, y: 2)
                    .accessibilityLabel("You meet often")
            }
        }
    }
}
