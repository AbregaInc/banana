#if !BANANA_PUBLIC
import SwiftUI

struct MailDraftProvenance: View {
    let overnight: Bool

    var body: some View {
        Label(overnight ? "AI overnight draft" : "AI draft", systemImage: "sparkles")
            .font(.caption.weight(.medium))
            .foregroundStyle(DS.Palette.accent)
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, DS.Space.hair)
            .background(DS.Palette.accent.opacity(DS.Tint.soft), in: Capsule())
            .accessibilityLabel(overnight ? "AI prepared overnight draft" : "AI prepared draft")
            .accessibilityIdentifier(MailID.composerAssistantProvenance)
    }
}

struct MailAIOutcomePanel: View {
    let display: MailAIDisplay
    let feedback: MailAIFeedback
    @Binding var form: MailPickerForm?
    let writing: Bool
    var noting: Bool = false
    var canUndo: Bool = false
    let write: () -> Void
    let dismiss: () -> Void
    var undo: (() -> Void)? = nil
    var discard: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            switch display {
            case .picker:
                if let form { picker(form) }
            case .line(let text):
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    BananaAIIcon(placement: .leading, size: 18)
                    Text(text).font(.subheadline).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    MailAIFeedbackRow(feedback: feedback)
                    closeButton
                }
                .accessibilityIdentifier(MailID.composerAssistantLine)
            case .draft:
                draftProvenanceBar
            }
        }
    }

    private var draftProvenanceBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.s) {
                draftProvenanceLeading
                Spacer(minLength: 0)
                MailAIFeedbackRow(feedback: feedback, noting: noting)
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack(spacing: DS.Space.s) {
                    draftProvenanceLeading
                    Spacer(minLength: 0)
                }
                HStack(spacing: DS.Space.s) {
                    Spacer(minLength: 0)
                    MailAIFeedbackRow(feedback: feedback, noting: noting)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var draftProvenanceLeading: some View {
        MailDraftProvenance(overnight: feedback.overnight)
        if canUndo, let undo {
            Button("Undo", action: undo)
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(MailID.composerAssistantUndo)
        }
        if feedback.overnight, let discard {
            Button("Discard", role: .destructive, action: discard)
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(DS.Palette.danger)
                .accessibilityIdentifier(MailID.composerAssistantDiscard)
        }
    }

    private var closeButton: some View {
        Button(action: dismiss) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier(MailID.composerAssistantDismiss)
    }

    @ViewBuilder private func picker(_ value: MailPickerForm) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            ForEach(value.picker.questions.indices, id: \.self) { index in
                question(value, index)
            }
            if !value.picker.questions.contains(where: { $0.control == .text }) {
                TextField("Other answer", text: binding(\.other))
                    .textFieldStyle(.roundedBorder)
                    .disabled(writing)
                    .onSubmit { if value.canWrite { write() } }
                    .accessibilityIdentifier(MailID.composerAssistantOther)
            }
            HStack(spacing: DS.Space.s) {
                if writing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Write", action: write)
                        .buttonStyle(.borderedProminent)
                        .disabled(!value.canWrite)
                        .accessibilityIdentifier(MailID.composerAssistantWrite)
                }
                Spacer(minLength: 0)
                MailAIFeedbackRow(feedback: feedback)
                closeButton
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composerAssistantPicker)
    }

    @ViewBuilder private func question(_ value: MailPickerForm, _ index: Int) -> some View {
        let item = value.picker.questions[index]
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(item.question).font(.subheadline.weight(.medium))
            switch item.control {
            case .yesNo:
                HStack(spacing: DS.Space.s) { options(value, index) }
            case .pickOne, .pickMany:
                VStack(alignment: .leading, spacing: DS.Space.xs) { options(value, index) }
            case .dateTime:
                DatePicker(item.question, selection: Binding(
                    get: { form?.dates[index] ?? Self.nextHour },
                    set: { form?.dates[index] = $0 }), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
            case .amount:
                TextField("Amount", text: textBinding(index))
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
            case .text:
                TextField("Answer", text: textBinding(index))
                    .textFieldStyle(.roundedBorder)
            }
        }
        .disabled(writing)
    }

    @ViewBuilder private func options(_ value: MailPickerForm, _ index: Int) -> some View {
        ForEach(value.options(index), id: \.self) { option in
            let chosen = value.isChosen(option, at: index)
            Button { form?.choose(option, at: index) } label: {
                Text(option).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(MailChoiceButtonStyle(chosen: chosen))
            .controlSize(.small)
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }

    private func binding(_ path: WritableKeyPath<MailPickerForm, String>) -> Binding<String> {
        Binding(get: { form?[keyPath: path] ?? "" }, set: { form?[keyPath: path] = $0 })
    }

    private func textBinding(_ index: Int) -> Binding<String> {
        Binding(get: { form?.texts[index] ?? "" }, set: { form?.texts[index] = $0 })
    }

    private static var nextHour: Date {
        let calendar = Calendar.current
        let now = Date()
        return calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
    }
}

private struct MailChoiceButtonStyle: PrimitiveButtonStyle {
    let chosen: Bool
    func makeBody(configuration: Configuration) -> some View {
        if chosen {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }.buttonStyle(.borderedProminent)
        } else {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }.buttonStyle(.bordered)
        }
    }
}

struct MailAIFeedbackRow: View {
    let feedback: MailAIFeedback
    @State private var rated: ProblemReport.Rating?
    @State private var noting: Bool
    @State private var note = ""
    @FocusState private var focused: Bool

    init(feedback: MailAIFeedback, noting: Bool = false) {
        self.feedback = feedback
        _noting = State(initialValue: noting)
        _rated = State(initialValue: noting ? .down : nil)
    }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if noting {
                TextField("What was wrong?", text: $note)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(send)
                    .frame(minWidth: 160)
                    .accessibilityIdentifier(MailID.composerAssistantFeedbackNote)
                Button("Send", action: send)
                    .accessibilityIdentifier(MailID.composerAssistantFeedbackSend)
            } else {
                thumb(.up, "hand.thumbsup", "Good")
                thumb(.down, "hand.thumbsdown", "Bad")
            }
        }
        .font(.caption)
        .foregroundStyle(DS.Palette.quietText)
        .onChange(of: feedback) { _, _ in rated = nil; noting = false; note = "" }
    }

    private func thumb(_ rating: ProblemReport.Rating, _ symbol: String, _ label: String) -> some View {
        Button {
            guard rated == nil else { return }
            rated = rating
            if rating == .up {
                ProblemReporter.shared.rate(feedback.rating(.up))
            } else {
                noting = true
                focused = true
            }
        } label: {
            Image(systemName: rated == rating ? symbol + ".fill" : symbol)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityAddTraits(rated == rating ? .isSelected : [])
        .accessibilityIdentifier("mail.composer.assistant.rate.\(rating.rawValue)")
    }

    private func send() {
        ProblemReporter.shared.rate(feedback.rating(.down))
        ProblemReporter.shared.send(feedback.report(note: note))
        noting = false
        note = ""
    }
}

#if BANANA_AI
struct MailOvernightThreadBanner: View {
    struct LoadedOutcome: Equatable {
        let anchor: MailMessageID
        let run: MailAIRun
        let record: MailOvernightRecord?
    }

    #if DEBUG
    @MainActor static var debugPreview: LoadedOutcome? = nil
    #endif

    let session: MailSession
    let conversation: MailConversationID
    let isComposerOpen: Bool

    @State private var loaded: LoadedOutcome?
    @State private var form: MailPickerForm?
    @State private var questionIndex = 0
    @State private var dismissedLocally = false
    @State private var revision = 0
    @State private var hoveringDismiss = false

    init(session: MailSession, conversation: MailConversationID, isComposerOpen: Bool) {
        self.session = session
        self.conversation = conversation
        self.isComposerOpen = isComposerOpen
        #if DEBUG
        if let preview = Self.debugPreview {
            _loaded = State(initialValue: preview)
            if case .questions(let picker) = preview.run.outcome {
                _form = State(initialValue: MailPickerForm(picker))
            }
        }
        #endif
    }

    private struct Request: Equatable {
        let conversation: MailConversationID
        let revision: Int
    }

    var body: some View {
        let request = Request(conversation: conversation, revision: revision)
        VStack(spacing: 0) {
            if !isComposerOpen, !dismissedLocally, let loaded {
                switch loaded.run.outcome {
                case .questions:
                    if let form {
                        questionsBanner(loaded: loaded, form: form)
                    }
                case .note(let note):
                    noteBanner(loaded: loaded, text: note)
                default:
                    EmptyView()
                }
            }
        }
        .task(id: request) {
            await load()
        }
        .onChange(of: conversation) { _, _ in
            dismissedLocally = false
            questionIndex = 0
            loaded = nil
            form = nil
        }
        .onReceive(session.source.liveMailSource?.overnightReviewChanges ?? .init()) { changed in
            if let changed, !changed.contains(conversation) { return }
            revision &+= 1
        }
    }

    @MainActor
    private func load() async {
        #if DEBUG
        if let preview = Self.debugPreview {
            loaded = preview
            if case .questions(let picker) = preview.run.outcome {
                form = MailPickerForm(picker)
                session.marks.updateOvernightReviews([conversation: .questions])
            } else {
                form = nil
                session.marks.updateOvernightReviews([conversation: .note])
            }
            questionIndex = 0
            return
        }
        #endif
        guard let live = session.source.liveMailSource, let scope = live.draftContext else {
            loaded = nil
            form = nil
            return
        }
        guard let found = await live.overnightOutcome(for: conversation),
              let stored = MailAIStoredOutcome.decode(found.payload),
              stored.anchor == found.anchor.message,
              let run = stored.run,
              found.anchor.account == conversation.account else {
            loaded = nil
            form = nil
            return
        }
        guard stored.kind == .questions || stored.kind == .note else {
            loaded = nil
            form = nil
            return
        }
        let record = MailOvernightRecord(
            scope: scope,
            conversation: conversation,
            anchor: found.anchor,
            payload: found.payload
        )
        guard (try? await live.isCurrentOvernightReview(record)) == true, !Task.isCancelled else {
            loaded = nil
            form = nil
            return
        }
        let outcome = LoadedOutcome(anchor: found.anchor, run: run, record: record)
        if loaded != outcome {
            loaded = outcome
            questionIndex = 0
            if case .questions(let picker) = run.outcome {
                form = MailPickerForm(picker)
            } else {
                form = nil
            }
        }
    }

    private func dismiss(_ outcome: LoadedOutcome) {
        withAnimation(.snappy(duration: 0.18)) {
            dismissedLocally = true
        }
        PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightDismissed")
        if let record = outcome.record, let live = session.source.liveMailSource {
            Task {
                do {
                    _ = try await live.clearOvernightOutcome(matching: record)
                } catch {
                    dismissedLocally = false
                    session.showToast(MailToast(text: "Couldn’t dismiss this overnight reply.", action: nil))
                }
            }
        }
    }

    @ViewBuilder
    private func questionsBanner(loaded: LoadedOutcome, form currentForm: MailPickerForm) -> some View {
        let questions = currentForm.picker.questions
        let safeIndex = min(max(0, questionIndex), max(0, questions.count - 1))
        let item = questions[safeIndex]
        let answeredCount = currentForm.answers().count

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack(alignment: .center, spacing: DS.Space.s) {
                    Image(systemName: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(adaptiveBannerTint)
                    Text(item.question)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if questions.count > 1 {
                        HStack(spacing: 6) {
                            Text(answeredCount > 0
                                 ? "\(safeIndex + 1) of \(questions.count) · \(answeredCount) answered"
                                 : "\(safeIndex + 1) of \(questions.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            HStack(spacing: 0) {
                                Button {
                                    questionIndex = max(0, safeIndex - 1)
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.caption2.weight(.semibold))
                                        .frame(width: 22, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(safeIndex == 0)
                                .foregroundStyle(Color.primary)
                                .help("Previous question")
                                Rectangle()
                                    .fill(Color.primary.opacity(0.12))
                                    .frame(width: 1, height: 12)
                                Button {
                                    questionIndex = min(questions.count - 1, safeIndex + 1)
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .frame(width: 22, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(safeIndex >= questions.count - 1)
                                .foregroundStyle(Color.primary)
                                .help("Next question")
                            }
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                        }
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 14)
                            .padding(.horizontal, 2)
                    }
                    dismissButton { dismiss(loaded) }
                }

                HStack(alignment: .center, spacing: DS.Space.s) {
                    questionControls(currentForm, index: safeIndex)
                    if item.control != .text && item.control != .amount {
                        TextField("Other answer…", text: Binding(
                            get: { form?.other ?? "" },
                            set: { form?.other = $0 }
                        ))
                        .textFieldStyle(.plain)
                        .font(.footnote)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 140, maxWidth: 260)
                        .frame(height: 24)
                        .background(inputSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .onSubmit {
                            if let activeForm = form, activeForm.canWrite {
                                session.submitOvernightAnswer(
                                    conversation: conversation,
                                    anchor: loaded.anchor,
                                    run: loaded.run,
                                    record: loaded.record,
                                    form: activeForm
                                )
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    let canDraft = form?.canWrite ?? false
                    Button {
                        guard let activeForm = form, activeForm.canWrite else { return }
                        session.submitOvernightAnswer(
                            conversation: conversation,
                            anchor: loaded.anchor,
                            run: loaded.run,
                            record: loaded.record,
                            form: activeForm
                        )
                    } label: {
                        Text("Draft Reply")
                    }
                    #if os(macOS)
                    .buttonStyle(.primarySmall)
                    #else
                    .buttonStyle(.borderedProminent)
                    .tint(DS.Palette.accent)
                    .controlSize(.small)
                    #endif
                    .disabled(!canDraft)
                    .accessibilityIdentifier("mail.overnight.thread.draft")
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, 10)
            .background(DS.Palette.accent.opacity(0.06))
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.overnight.thread.banner")
    }

    private var adaptiveBannerTint: Color {
        #if os(macOS)
        Color(nsColor: .linkColor)
        #else
        DS.Palette.accent
        #endif
    }

    private var inputSurface: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    @ViewBuilder
    private func questionControls(_ value: MailPickerForm, index: Int) -> some View {
        let item = value.picker.questions[index]
        switch item.control {
        case .yesNo, .pickOne, .pickMany:
            HStack(spacing: DS.Space.xs) {
                optionButtons(value, index: index)
            }
        case .dateTime:
            DatePicker(item.question, selection: Binding(
                get: { form?.dates[index] ?? Date() },
                set: { form?.dates[index] = $0 }
            ), displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            .controlSize(.small)
        case .amount, .text:
            TextField(item.control == .amount ? "Amount" : "Answer…", text: Binding(
                get: { form?.texts[index] ?? "" },
                set: { form?.texts[index] = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func optionButtons(_ value: MailPickerForm, index: Int) -> some View {
        ForEach(value.options(index), id: \.self) { option in
            let chosen = value.isChosen(option, at: index)
            Button {
                form?.choose(option, at: index)
                if !chosen, value.picker.questions[index].control != .pickMany,
                   index + 1 < value.picker.questions.count {
                    questionIndex = index + 1
                }
            } label: {
                HStack(spacing: 4) {
                    if chosen {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.bold))
                    }
                    Text(option)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(chosen ? adaptiveBannerTint : Color.primary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    chosen ? adaptiveBannerTint.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(chosen ? adaptiveBannerTint.opacity(0.65) : Color.primary.opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func noteBanner(loaded: LoadedOutcome, text: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: DS.Space.s) {
                Image(systemName: "sparkles")
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.accent)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Reply") {
                    session.openOvernightReply(conversation: conversation, anchor: loaded.anchor)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                dismissButton { dismiss(loaded) }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, 9)
            .background(.bar)
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.overnight.thread.banner")
    }

    private func dismissButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hoveringDismiss ? Color.primary : Color.secondary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hoveringDismiss ? Color.primary.opacity(0.08) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hoveringDismiss = $0 }
        .help("Dismiss")
        #endif
        .accessibilityLabel("Dismiss")
        .accessibilityIdentifier("mail.overnight.thread.dismiss")
    }
}
#endif
#endif
