#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailComposerFiles: ObservableObject {

    struct Pending: Identifiable, Equatable, Sendable {
        let id = UUID()
        var name: String
    }

    struct Removed: Equatable {
        var attachment: MailDraftAttachment
        var index: Int
    }

    @Published private(set) var items: [MailDraftAttachment] = [] {
        didSet { shown = items.filter { $0.contentID == nil }.map(MailDraftAttachmentDisplay.init) }
    }
    @Published private(set) var shown: [MailDraftAttachmentDisplay] = []
    @Published private(set) var pending: [Pending] = [] {
        didSet {
            if pending.isEmpty, notice == MailAttachmentText.attaching.text { notice = nil }
        }
    }
    @Published private(set) var notice: String?
    @Published var preview: URL?
    @Published var isTargeted = false

    private let source: MailSource
    var draftID: () -> MailDraftID? = { nil }
    var editToken: () -> String? = { nil }
    var whenReady: () async -> Void = {}
    var changed: () -> Void = {}

    private var touched = false
    private var queue: Task<Void, Never>?

    init(source: MailSource) {
        self.source = source
    }

    var isEmpty: Bool { shown.isEmpty && pending.isEmpty }
    var bytes: Int { items.reduce(0) { $0 + $1.bytes } }
    var encodedBytes: Int { MailAttachmentSize.encoded(items.map(\.bytes)) }
    var isOver: Bool { encodedBytes > MailTuning.maxEncodedBytes }

    var summary: String? {
        guard !shown.isEmpty else { return nil }
        if isOver { return MailAttachmentText.overTheLimit(bytes: bytes) }
        guard items.count > 1 else { return nil }
        return MailAttachmentText.summary(count: shown.count, bytes: bytes)
    }

    var isChanged: Bool { touched }

    func adopt(_ attachments: [MailDraftAttachment]) {
        items = attachments
        touched = false
    }

    func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let waiting = urls.map { Pending(name: MailFileName.safe($0.lastPathComponent)) }
        if pending.isEmpty { notice = nil }
        pending.append(contentsOf: waiting)
        enqueue(Array(zip(urls, waiting)))
    }

    func beginImport(named name: String) -> Pending {
        if pending.isEmpty { notice = nil }
        let chip = Pending(name: MailFileName.safe(name))
        pending.append(chip)
        return chip
    }

    func finishImport(_ chip: Pending, url: URL?) {
        guard let index = pending.firstIndex(where: { $0.id == chip.id }) else {
            if let url { Task { await MailIntake.discard(url) } }
            return
        }
        guard let url else {
            notice = MailAttachmentText.couldNotAttach(chip.name)
            pending.remove(at: index)
            return
        }
        pending[index].name = MailFileName.safe(url.lastPathComponent)
        enqueue([(url, pending[index])])
    }

    private func enqueue(_ imports: [(URL, Pending)]) {
        let before = queue
        queue = Task { @MainActor [weak self] in
            await before?.value
            await self?.whenReady()
            for (url, chip) in imports {
                if let self { await self.addOne(url, chip: chip) }
                else { await MailIntake.discard(url) }
            }
        }
    }

    func settle() async {
        await queue?.value
    }

    private func addOne(_ url: URL, chip: Pending) async {
        defer { pending.removeAll { $0.id == chip.id } }
        defer { Task { await MailIntake.discard(url) } }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let draft = draftID(),
              let size = await Task.detached(operation: { MailAttachmentSize.fileSize(url) }).value else {
            notice = MailAttachmentText.couldNotAttach(chip.name)
            return
        }
        if MailAttachmentSize.isOver(items.map(\.bytes) + [size]) {
            notice = MailAttachmentText.notAdded(chip.name, bytes: size)
            return
        }
        guard draftID() == draft, let added = await source.addAttachment(url, to: draft, basedOn: editToken()),
              draftID() == draft else {
            notice = MailAttachmentText.couldNotAttach(chip.name)
            return
        }
        items.append(added)
        touched = true
        changed()
    }

    func say(_ words: String) {
        notice = words
    }

    @discardableResult
    func remove(_ id: String) -> Removed? {
        guard let index = items.firstIndex(where: { $0.id == id }), let draft = draftID() else { return nil }
        let attachment = items.remove(at: index)
        source.removeAttachment(id, from: draft, basedOn: editToken())
        touched = true
        notice = nil
        changed()
        return Removed(attachment: attachment, index: index)
    }

    func restore(_ removed: Removed) {
        guard let draft = draftID() else { return }
        guard let file = removed.attachment.file else {
            guard !items.contains(where: { $0.id == removed.attachment.id }) else { return }
            items.insert(removed.attachment, at: min(removed.index, items.count))
            touched = true
            changed()
            return
        }
        let chip = beginImport(named: removed.attachment.name)
        let before = queue
        queue = Task { @MainActor [weak self] in
            await before?.value
            guard let self else { return }
            defer { self.pending.removeAll { $0.id == chip.id } }
            guard self.draftID() == draft,
                  let back = await self.source.addAttachment(file, to: draft, basedOn: self.editToken()),
                  self.draftID() == draft else {
                self.notice = MailAttachmentText.couldNotAttach(chip.name)
                return
            }
            self.items.insert(back, at: min(removed.index, self.items.count))
            self.touched = true
            self.changed()
        }
    }

    func look(at id: String) {
        guard let attachment = items.first(where: { $0.id == id }), let file = attachment.file else { return }
        let kind = MailAttachmentKind.of(name: attachment.name, mimeType: "")
        guard !kind.isProgram, !attachment.isExecutable else { return }
        preview = file
    }
}

extension MailAttachmentDisplay {
    enum Transfer: Equatable {
        case save
        case download
        case share(URL)
    }

    func transfer(canChooseDestination: Bool) -> Transfer? {
        guard !isProgram else { return nil }
        if canChooseDestination { return .save }
        if let localFile { return .share(localFile) }
        return .download
    }
}

@MainActor
final class MailAttachmentOpener: ObservableObject {
    @Published var preview: URL?
    @Published var export: MailAttachmentDisplay?
    @Published private(set) var notice: String?
    @Published private(set) var waiting: MailAttachmentID?
    @Published private(set) var failed: Set<MailAttachmentID> = []

    private let source: MailSource
    private let timeout: Duration
    private var deadline: Task<Void, Never>?
    private var watching: AnyCancellable?

    init(source: MailSource, timeout: Duration = .seconds(45)) {
        self.source = source
        self.timeout = timeout
    }

    func progress(for id: MailAttachmentID) -> MailProgress { source.attachmentProgress(id) }

    private enum Action { case preview, save, download }
    private var action: Action = .preview

    func open(_ file: MailAttachmentDisplay) {
        select(file, action: .preview)
    }

    func save(_ file: MailAttachmentDisplay) {
        select(file, action: .save)
    }

    func download(_ file: MailAttachmentDisplay) {
        select(file, action: .download)
    }

    func exportFailed() {
        notice = "Couldn’t save the attachment. Try again."
    }

    private func select(_ file: MailAttachmentDisplay, action: Action) {
        deadline?.cancel()
        watching = nil
        waiting = nil
        self.action = action
        if preview != nil { preview = nil }
        if export != nil { export = nil }
        notice = nil
        guard !file.isProgram else {
            notice = "\u{201C}\(file.name)\u{201D} \u{2014} " + MailAttachmentText.program
            return
        }
        failed.remove(file.id)
        if let url = file.localFile {
            switch action {
            case .preview: preview = url
            case .save: export = file
            case .download: break
            }
        } else {
            request(file.id)
        }
    }

    private func request(_ id: MailAttachmentID) {
        waiting = id
        let progress = source.attachmentProgress(id)
        watching = progress.$state.dropFirst().sink { [weak self] state in
            guard case .failed = state else { return }
            Task { @MainActor in self?.fail(id) }
        }
        deadline?.cancel()
        let timeout = self.timeout
        deadline = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.fail(id)
        }
        source.fetchAttachment(id)
    }

    private func fail(_ id: MailAttachmentID) {
        guard waiting == id else { return }
        waiting = nil
        failed.insert(id)
        deadline?.cancel(); watching = nil
    }

    func update(_ messages: [MailMessageDisplay]) {
        guard let waiting else { return }
        guard let file = messages.lazy.flatMap(\.files).first(where: { $0.id == waiting }) else {
            self.waiting = nil
            deadline?.cancel()
            watching = nil
            return
        }
        guard file.localFile != nil || file.isProgram else { return }
        select(file, action: action)
    }
}

#endif
