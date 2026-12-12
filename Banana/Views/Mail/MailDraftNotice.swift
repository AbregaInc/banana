#if !BANANA_PUBLIC
import SwiftUI

struct MailDraftNotice: View {
    let session: MailSession
    @ObservedObject var status: MailStatus
    @State private var answering = Set<MailQuestion.ID>()
    @State private var subjects: [MailDraftID: String] = [:]

    var body: some View {
        ForEach(status.value.questions) { question in
            switch question.kind {
            case .draftChangedElsewhere(let id):
                VStack(alignment: .leading) {
                    Text("\(subjects[id] ?? "Draft") changed elsewhere")
                    HStack {
                        actions(question, draft: id)
                    }
                }
                .task(id: id) { await loadSubject(id) }
            case .sendUnconfirmed(let id, _):
                VStack(alignment: .leading) {
                    Text("Send not confirmed: \(subjects[id] ?? "Draft")")
                    actions(question, draft: id)
                }
                .task(id: id) { await loadSubject(id) }
            default: EmptyView()
            }
        }
    }

    private func loadSubject(_ id: MailDraftID) async {
        if let draft = await session.source.draft(id) {
            subjects[id] = draft.subject.isEmpty ? "Untitled draft" : draft.subject
        }
    }

    private func actions(_ question: MailQuestion, draft: MailDraftID) -> some View {
        ForEach(question.choices, id: \.self) { choice in
            if let title = choice.draftActionTitle {
                Button(title) {
                    guard answering.insert(question.id).inserted else { return }
                    Task { @MainActor in
                        await session.resolveDraftQuestion(draft, choice: choice)
                        answering.remove(question.id)
                    }
                }
                .disabled(answering.contains(question.id))
                .accessibilityIdentifier("mail.draft." + choice.rawValue)
            }
        }
    }
}

extension MailChoice {
    var draftActionTitle: String? {
        switch self {
        case .keepMine: "Keep mine"
        case .useOther: "Use Gmail's"
        case .keepAsDraft: MailScheduleCopy.keepAsDraft
        case .checkAgain: "Check again"
        default: nil
        }
    }
}
#endif
