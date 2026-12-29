#if !BANANA_PUBLIC
import Foundation

enum MailRecipientField: Hashable, Sendable {
    case to, cc, bcc

    static let all: [MailRecipientField] = [.to, .cc, .bcc]

    var label: String {
        switch self {
        case .to: "To"
        case .cc: "Cc"
        case .bcc: "Bcc"
        }
    }

    var field: MailComposerModel.Field {
        switch self {
        case .to: .to
        case .cc: .cc
        case .bcc: .bcc
        }
    }
}

struct MailRecipientRowFrames: Equatable, Sendable {
    struct Columns: Equatable, Sendable {
        var label: CGFloat = 0
        var field: CGFloat = 0

        mutating func include(label: CGFloat, minimum: CGFloat, copies: CGFloat, gap: CGFloat) {
            self.label = max(self.label, label)
            let end = copies > 0 ? gap + copies : 0
            field = max(field, gap + minimum + end)
        }

        func stacks(in width: CGFloat?) -> Bool {
            guard let width, width.isFinite else { return false }
            return width < label + field
        }
    }

    let label: CGRect
    let entry: CGRect
    let copies: CGRect
    let size: CGSize

    static func inlineMinimum(ideal: CGFloat, typing: CGFloat, target: CGFloat, gap: CGFloat) -> CGFloat {
        min(ideal, max(typing, 4 * target + gap))
    }

    static func readableWidth(chips: ArraySlice<CGSize>, typing: CGFloat, gap: CGFloat) -> CGFloat {
        guard let last = chips.last else { return typing }
        let end = typing > 0 ? gap + typing : 0
        return chips.dropLast().reduce(last.width + end) { max($0, $1.width) }
    }

    static func lastChipLimit(width: CGFloat, typing: CGFloat, gap: CGFloat) -> CGFloat {
        guard typing > 0, width >= 3 * typing + gap else { return width }
        return width - typing - gap
    }

    init(width proposal: CGFloat?, label title: CGSize, copies action: CGSize, minimum: CGFloat,
         target: CGFloat, gap: CGFloat, stacked: Bool, measureEntry: (CGFloat?) -> CGSize) {
        let width = proposal.flatMap { $0.isFinite ? max(0, $0) : nil }
        let end = action.width > 0 ? action.width + gap : 0
        let used = title.width + gap + end
        let below = stacked || (width.map { $0 < used + minimum } ?? false)
        let field = measureEntry(width.map { below ? $0 : $0 - used })
        let span = max(width ?? (below ? max(title.width + end, field.width) : used + field.width),
                       title.width, action.width)
        if below {
            let wrap = action.width > 0 && title.width + end > span
            let top = wrap ? title.height + action.height : max(title.height, action.height)
            label = CGRect(origin: CGPoint(x: 0, y: wrap ? 0 : (top - title.height) / 2), size: title)
            copies = CGRect(origin: CGPoint(x: span - action.width, y: wrap ? title.height : (top - action.height) / 2), size: action)
            entry = CGRect(x: 0, y: top, width: span, height: field.height)
        } else {
            let first = max(title.height, action.height, min(target, field.height))
            label = CGRect(origin: CGPoint(x: 0, y: (first - title.height) / 2), size: title)
            copies = CGRect(origin: CGPoint(x: span - action.width, y: (first - action.height) / 2), size: action)
            entry = CGRect(x: title.width + gap, y: max(0, (first - field.height) / 2), width: span - used, height: field.height)
        }
        size = CGSize(width: span, height: max(label.maxY, copies.maxY, entry.maxY))
    }
}

struct MailAddressLines: Equatable, Sendable {
    let address: String
    let primary: String
    let detail: String?

    init(name: String?, address: String, fromTheirMail: Bool = false) {
        self.address = address
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if fromTheirMail {
            primary = address
            detail = "from their mail"
        } else if name.isEmpty || name.caseInsensitiveCompare(address) == .orderedSame {
            primary = address
            detail = nil
        } else {
            primary = name
            detail = address
        }
    }

    var spoken: String { detail.map { "\(primary), \($0)" } ?? primary }

    static func match(in text: String, query: String) -> Range<String.Index>? {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        return text.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
    }

    var wrappingAddress: String {
        var value = address
        if let domain = value.lastIndex(of: "@") { value.insert("\u{200B}", at: domain) }
        return value
    }
}

struct MailRecipientSummary: Equatable, Sendable {
    let first: MailPerson
    let additionalTo: Int
    let cc: Int
    let bcc: Int

    private static func counts(additionalTo: Int, cc: Int, bcc: Int) -> [String] {
        var parts: [String] = []
        if additionalTo > 0 { parts.append("+\(additionalTo)") }
        if cc > 0 { parts.append("Cc \(cc)") }
        if bcc > 0 { parts.append("Bcc \(bcc)") }
        return parts
    }

    var counts: String {
        Self.counts(additionalTo: additionalTo, cc: cc, bcc: bcc).joined(separator: " · ")
    }

    static func preview(to: [MailPerson], cc: Int, bcc: Int) -> String? {
        var parts = counts(additionalTo: to.count - 1, cc: cc, bcc: bcc)
        if let first = to.first { parts.insert("To " + first.chipLabel, at: 0) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var spoken: String {
        var parts = ["To \(first.address)"]
        if additionalTo > 0 { parts.append("and \(additionalTo) more") }
        if cc > 0 { parts.append("Cc \(cc)") }
        if bcc > 0 { parts.append("Bcc \(bcc)") }
        return parts.joined(separator: ", ")
    }
}

extension MailComposerModel {

    func people(in field: MailRecipientField) -> [MailPerson] {
        switch field {
        case .to: to
        case .cc: cc
        case .bcc: bcc
        }
    }

    func text(of field: MailRecipientField) -> String {
        switch field {
        case .to: toText
        case .cc: ccText
        case .bcc: bccText
        }
    }

    func setText(_ text: String, of field: MailRecipientField) {
        switch field {
        case .to: toText = text
        case .cc: ccText = text
        case .bcc: bccText = text
        }
    }

    func field(of person: MailPerson) -> MailRecipientField? {
        let key = person.address.lowercased()
        return MailRecipientField.all.first { field in
            people(in: field).contains { $0.address.lowercased() == key }
        }
    }

    func shows(_ field: MailRecipientField) -> Bool {
        field == .to || revealed.contains(field) || !people(in: field).isEmpty
            || !text(of: field).isEmpty
    }

    func hiddenCopies(summarized: Bool) -> [MailRecipientField] {
        let copies = [MailRecipientField.cc, .bcc]
        if summarized { return cc.isEmpty && bcc.isEmpty ? copies : [] }
        return copies.filter { !shows($0) }
    }

    var hiddenRows: [MailRecipientField] { hiddenCopies(summarized: false) }

    var copyRevealRow: MailRecipientField? {
        guard !hiddenRows.isEmpty else { return nil }
        return shows(.cc) ? .cc : .to
    }

    func recipientSummary(focused: Field?) -> MailRecipientSummary? {
        guard isReady, !isResolving, let first = to.first,
              !isEditingDisabled, !isChoosingFrom, suggestions.isEmpty,
              MailRecipientField.all.allSatisfy({ field in
                  text(of: field).isEmpty && focused != field.field
                      && !(awaitingFocus && focusRequest?.field == field.field)
              }) else { return nil }
        return MailRecipientSummary(first: first, additionalTo: to.count - 1, cc: cc.count, bcc: bcc.count)
    }
}

#endif
