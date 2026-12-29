#if !BANANA_PUBLIC
import Foundation

extension MailSession {

    func removeAttachment(_ id: String, from composer: MailComposerModel) {
        guard let removed = composer.files.remove(id) else { return }
        let name = MailFileName.safe(removed.attachment.name)
        let version = composer.openedVersion
        present(MailAttachmentText.removed(name)) { [weak self, weak composer] in
            guard let composer, self?.composer === composer, composer.openedVersion == version else { return }
            composer.files.restore(removed)
        }
    }
}

#endif
