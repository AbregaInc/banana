#if !BANANA_PUBLIC
import Foundation

extension MailComposerModel {

    var showsFrom: Bool { identities.count > 1 }

    var canPutSignatureBack: Bool { signature == nil && from?.hasSignature == true }

    func changeFrom(to identity: MailIdentity) {
        isChoosingFrom = false
        guard identity != from, isReady else { return }
        from = identity
        draft?.from = identity
        swapSignature(for: identity.address)
    }

    func removeSignature() {
        guard signature != nil else { return }
        signature = nil
        draft?.signature = nil
        edited()
    }

    func putSignatureBack() {
        guard let from, canPutSignatureBack else { return }
        swapSignature(for: from.address)
    }

    func waitForIdentity() async {
        await identityChange?.value
    }

    private func swapSignature(for address: String) {
        guard let id = draftID else { return }
        flush()
        identityChange?.cancel()
        identityChange = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let changed = await self.source.changeIdentity(of: id, to: address),
                  !Task.isCancelled, self.from?.address == changed.from.address else { return }
            self.signature = changed.signature
            self.draft?.from = changed.from
            self.draft?.signature = changed.signature
            self.edited()
        }
    }
}

#endif
