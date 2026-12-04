#if !BANANA_PUBLIC
import Foundation

extension MailSession {

    func removeAttachment(_ id: String, from composer: MailComposerModel) {
        guard let removed = composer.files.remove(id) else { return }
        let name = MailFileName.safe(removed.attachment.name)
        present(MailAttachmentText.removed(name)) { [weak composer] in
            composer?.files.restore(removed)
        }
    }
}

#endif
