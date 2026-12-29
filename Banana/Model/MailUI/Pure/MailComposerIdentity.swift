#if !BANANA_PUBLIC
import Foundation

extension MailComposerModel {

    var showsFrom: Bool { identities.count > 1 }

    func showsFromInHeader(accessibilitySize: Bool) -> Bool {
        showsFrom && !accessibilitySize && !isChoosingFrom
    }

    var alternateSenders: [MailIdentity] { identities.filter { $0 != from } }

    var canPutSignatureBack: Bool { signature == nil && from?.hasSignature == true && !isChangingIdentity }

    func changeFrom(to identity: MailIdentity) {
        isChoosingFrom = false
        guard identity != from, identities.contains(identity) else { return }
        swapSignature(for: identity)
    }

    func removeSignature() {
        guard signature != nil, !isChangingIdentity, !isEditingDisabled, !isResolving else { return }
        identityNotice = nil
        signature = nil
        draft?.signature = nil
        edited()
    }

    func putSignatureBack() {
        guard let from, canPutSignatureBack else { return }
        swapSignature(for: from)
    }

    func waitForIdentity() async {
        await identityChange?.value
    }

    private func swapSignature(for identity: MailIdentity) {
        guard isReady, let id = draftID, !isEditingDisabled, !isResolving, !isSwitchingReply else { return }
        let previous = identityChange
        if previous == nil { flush() }
        previous?.cancel()
        let version = openedVersion
        let restoring = identity == from
        identityNotice = nil
        from = identity
        identityChange = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.openedVersion == version else { return }
            let changed = await self.source.changeIdentity(of: id, to: identity.address)
            guard !Task.isCancelled, self.openedVersion == version else { return }
            self.identityChange = nil
            guard let changed, changed.id == id, changed.from.account == identity.account,
                  changed.from.address.lowercased() == identity.address.lowercased(),
                  !restoring || changed.signature != nil else {
                self.from = self.draft?.from
                self.identityNotice = restoring ? .signature : .sender
                self.edited()
                return
            }
            self.from = changed.from
            self.signature = changed.signature
            self.draft?.from = changed.from
            self.draft?.signature = changed.signature
            self.edited()
        }
    }
}

#endif
