#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailComposerFiles: ObservableObject {

    struct Pending: Identifiable, Equatable {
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
    @Published private(set) var pending: [Pending] = []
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
        return isOver ? MailAttachmentText.overTheLimit(bytes: bytes)
            : MailAttachmentText.summary(count: shown.count, bytes: bytes)
    }

    var isChanged: Bool { touched }

    func adopt(_ attachments: [MailDraftAttachment]) {
        items = attachments
        touched = false
    }

    func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let waiting = urls.map { Pending(name: MailFileName.safe($0.lastPathComponent)) }
        pending.append(contentsOf: waiting)
        let before = queue
        queue = Task { @MainActor [weak self] in
            await before?.value
            await self?.whenReady()
            for (url, chip) in zip(urls, waiting) {
                await self?.addOne(url, chip: chip)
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
        guard let added = await source.addAttachment(url, to: draft, basedOn: editToken()) else {
            notice = MailAttachmentText.couldNotAttach(chip.name)
            return
        }
        items.append(added)
        touched = true
        notice = nil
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
        guard let file = removed.attachment.file, let draft = draftID() else { return }
        Task { @MainActor [weak self] in
            guard let self, let back = await self.source.addAttachment(file, to: draft, basedOn: self.editToken()) else { return }
            self.items.insert(back, at: min(removed.index, self.items.count))
            self.touched = true
            self.notice = nil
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
