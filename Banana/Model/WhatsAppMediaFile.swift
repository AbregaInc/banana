import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WhatsAppMediaFile {
    static func openable(_ file: URL, mimeType: String?) -> URL {
        let essence = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        let stated = essence.flatMap { UTType(mimeType: $0) }.flatMap { $0.isDeclared && $0 != .data ? $0 : nil }
        let named = UTType(filenameExtension: file.pathExtension).flatMap { $0.isDeclared ? $0 : nil }
        if let named, stated.map(named.conforms(to:)) ?? true { return file }
        guard let wanted = stated ?? sniffed(file), let preferred = wanted.preferredFilenameExtension,
              named.map({ !$0.conforms(to: wanted) }) ?? true else { return file }
        return file.deletingPathExtension().appendingPathExtension(preferred)
    }

    static func linked(_ file: URL, mimeType: String?) -> URL {
        let openable = openable(file, mimeType: mimeType)
        guard openable != file else { return file }
        let manager = FileManager.default
        func identity(_ url: URL) -> Int? { (try? manager.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.systemFileNumber] as? Int }
        if let shared = identity(openable), shared == identity(file) { return openable }
        try? manager.removeItem(at: openable)
        do { try manager.linkItem(at: file, to: openable) } catch {
            do { try manager.copyItem(at: file, to: openable) } catch { return file }
        }
        return openable
    }

    static func renamed(_ file: URL, mimeType: String?) -> URL {
        let openable = openable(file, mimeType: mimeType)
        guard openable != file else { return file }
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: openable.path(percentEncoded: false)) { try manager.removeItem(at: openable) }
            try manager.moveItem(at: file, to: openable)
        } catch { return file }
        return openable
    }

    private static func sniffed(_ file: URL) -> UTType? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) else { return nil }
        return UTType(identifier as String)
    }
}
