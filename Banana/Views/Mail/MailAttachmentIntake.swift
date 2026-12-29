#if !BANANA_PUBLIC
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import UIKit
#else
import AppKit
#endif

enum MailIncoming {

    static let types: [UTType] = [.fileURL, .image]

    @MainActor
    @discardableResult
    static func receive(_ providers: [NSItemProvider], into files: MailComposerFiles) -> Bool {
        let wanted = providers.filter { provider in
            types.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        for provider in wanted {
            let chip = files.beginImport(named: provider.suggestedName ?? "Attachment")
            load(provider) { kept in
                Task { @MainActor in files.finishImport(chip, url: kept) }
            }
        }
        return !wanted.isEmpty
    }

    private static func load(_ provider: NSItemProvider, completion: @escaping @Sendable (URL?) -> Void) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let url, url.isFileURL else { return completion(nil) }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                completion(try? MailIntake.copy(url, into: MailIntake.folder).url)
            }
        } else if let picture = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            let name = provider.suggestedName ?? "Pasted picture"
            provider.loadFileRepresentation(forTypeIdentifier: picture) { url, _ in
                guard let url else { return completion(nil) }
                let ext = url.pathExtension
                completion(try? MailIntake.copy(url, into: MailIntake.folder,
                                                named: ext.isEmpty ? name : name + "." + ext).url)
            }
        } else {
            completion(nil)
        }
    }
}

#if os(iOS)
extension MailIncoming {
    @MainActor
    static func pasteFromPasteboard(into files: MailComposerFiles) {
        let pasteboard = UIPasteboard.general
        guard pasteboard.hasImages || pasteboard.hasURLs, receive(pasteboard.itemProviders, into: files) else {
            files.say(MailAttachmentText.nothingToPaste)
            return
        }
    }
}
#endif

#if os(macOS)
extension MailIncoming {
    @MainActor
    static func pasteFromPasteboard(into files: MailComposerFiles) {
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            files.add(urls)
            return
        }
        let png = pasteboard.data(forType: .png)
        guard let data = png ?? pasteboard.data(forType: .tiff) else {
            files.say(MailAttachmentText.nothingToPaste)
            return
        }
        let name = png == nil ? "Pasted picture.tiff" : "Pasted picture.png"
        let chip = files.beginImport(named: name)
        Task {
            let url = await MailIntake.keep(data, named: name)
            files.finishImport(chip, url: url)
        }
    }
}
#endif

extension View {
    func mailAttachmentIntake(_ files: MailComposerFiles) -> some View {
        modifier(MailAttachmentIntake(files: files))
    }
}

private struct MailAttachmentIntake: ViewModifier {
    @ObservedObject var files: MailComposerFiles

    func body(content: Content) -> some View {
        content
            .onDrop(of: MailIncoming.types, isTargeted: $files.isTargeted) { providers in
                MailIncoming.receive(providers, into: files)
            }
            .overlay {
                if files.isTargeted {
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .strokeBorder(DS.Palette.accent, lineWidth: DS.Space.hair)
                        .allowsHitTesting(false)
                }
            }
    }
}

#if os(iOS)
struct MailPickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            guard let kept = try? MailIntake.copy(received.file, into: MailIntake.folder).url else {
                throw CocoaError(.fileWriteUnknown)
            }
            return MailPickedFile(url: kept)
        }
    }
}
#endif

#endif
