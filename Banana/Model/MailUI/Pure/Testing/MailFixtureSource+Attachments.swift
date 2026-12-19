#if !BANANA_PUBLIC
#if DEBUG || MAIL_FIXTURES
import Foundation
import UniformTypeIdentifiers

extension MailFixtureSource {

    func addAttachment(_ file: URL, to draft: MailDraftID) async -> MailDraftAttachment? {
        guard drafts[draft] != nil else { return nil }
        if let index = removedFiles[draft]?.firstIndex(where: { $0.file == file }) {
            let back = removedFiles[draft]!.remove(at: index)
            attach(back, to: draft)
            return back
        }
        guard let kept = await MailSampleFiles.stage(copyOf: file, in: MailSampleFiles.folder(forDraft: draft)),
              drafts[draft] != nil else { return nil }
        let kind = MailAttachmentKind.of(name: kept.name, mimeType: "")
        let attachment = MailDraftAttachment(id: UUID().uuidString, name: kept.name, bytes: kept.bytes,
                                             file: kept.url, isExecutable: kind.isProgram)
        attach(attachment, to: draft)
        return attachment
    }

    func removeAttachment(_ id: String, from draft: MailDraftID) {
        guard var stored = drafts[draft], let index = stored.attachments.firstIndex(where: { $0.id == id }) else { return }
        removedFiles[draft, default: []].append(stored.attachments.remove(at: index))
        stored.encodedBytes = Self.encodedBytes(of: stored)
        drafts[draft] = stored
    }

    private func attach(_ attachment: MailDraftAttachment, to draft: MailDraftID) {
        guard var stored = drafts[draft] else { return }
        stored.attachments.append(attachment)
        stored.encodedBytes = Self.encodedBytes(of: stored)
        drafts[draft] = stored
    }

    nonisolated static func encodedBytes(of draft: MailDraft) -> Int {
        MailAttachmentSize.encoded(draft.attachments.map(\.bytes)) + MailPlainText.string(draft.body).utf8.count
    }

    func forwardedAttachments(of message: MailMessage, in draft: MailDraftID) async -> [MailDraftAttachment] {
        var carried: [MailDraftAttachment] = []
        for original in message.attachments {
            let file: URL?
            if let local = original.localFile {
                file = local
            } else {
                file = await standInFile(for: original, folder: MailSampleFiles.folder(forDraft: draft))
            }
            carried.append(MailDraftAttachment(id: UUID().uuidString, name: original.name, bytes: original.bytes,
                                               file: file, isExecutable: original.isExecutable))
        }
        return carried
    }

    nonisolated static func sentAttachments(of draft: MailDraft, message: MailMessageID) -> [MailAttachment] {
        draft.attachments.enumerated().map { part, attached in
            let type = MailAttachmentKind.type(ofName: attached.name)
            return MailAttachment(id: MailAttachmentID(message: message, part: String(part)), name: attached.name,
                                  mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                                  typeMismatch: false, bytes: attached.bytes, localFile: attached.file,
                                  isBodyImage: false, isExecutable: attached.isExecutable)
        }
    }

    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress {
        if let existing = attachmentProgresses[id] { return existing }
        let created = MailProgress()
        attachmentProgresses[id] = created
        return created
    }

    func fetchAttachment(_ id: MailAttachmentID) {
        let progress = attachmentProgress(id)
        progress.state = .queued
        if ProcessInfo.processInfo.arguments.contains("--mail-attachment-missing") {
            Task { @MainActor in progress.state = .failed(.missing) }
            return
        }
        let thread = MailConversationID(account: id.message.account,
                                        thread: String(id.message.message.prefix { $0 != "~" }))
        guard let stored = threads[thread],
              let message = stored.conversation.messages.first(where: { $0.id == id.message }),
              let attachment = message.attachments.first(where: { $0.id == id }),
              attachment.localFile == nil else {
            progress.state = threads[thread] == nil ? .failed(.missing) : .done
            return
        }
        let sender = message.from.address
        Task { @MainActor [weak self] in
            guard let self,
                  let url = await self.standInFile(for: attachment, folder: MailSampleFiles.folder(forMessage: id.message),
                                                   sender: sender),
                  var current = self.threads[thread],
                  let at = current.conversation.messages.firstIndex(where: { $0.id == id.message }),
                  let part = current.conversation.messages[at].attachments.firstIndex(where: { $0.id == id })
            else { return }
            current.conversation.messages[at].attachments[part].localFile = url
            self.threads[thread] = current
            progress.fraction = 1; progress.state = .done
            self.publish()
        }
    }

    private func standInFile(for attachment: MailAttachment, folder: URL, sender: String? = nil) async -> URL? {
        let type = UTType(mimeType: attachment.mimeType)
        let made = MailSampleFiles.standIn(named: attachment.name, actually: attachment.typeMismatch ? type?.preferredFilenameExtension : nil)
        return await MailSampleFiles.stage(made.data, named: attachment.name, type: made.type, in: folder, from: sender)
    }
}
#endif

#endif
