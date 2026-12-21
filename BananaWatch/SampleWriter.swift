import Foundation
import Compression

final class SampleWriter {
    let url: URL
    private let handle: FileHandle
    private let start: Date
    private let queue = DispatchQueue(label: "com.boris.banana.samplewriter")
    private var closed = false
    private var _count = 0
    private let write: (FileHandle, Data) throws -> Void
    private var writeFailed = false

    init?(sessionID: UUID, start: Date, resuming: Bool = false, directory: URL? = nil,
          write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) {
        self.write = write
        let dir = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Sessions", directoryHint: .isDirectory)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { return nil }
        url = dir.appending(path: "session-\(sessionID.uuidString).bin")

        if resuming {
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        } else {
            guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                  FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else { return nil }
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        if resuming {
            do {
                let bytes = try h.seekToEnd()
                let completeBytes = bytes - bytes % UInt64(FitnessSample.recordSize)
                if completeBytes != bytes { try h.truncate(atOffset: completeBytes) }
                try h.seek(toOffset: completeBytes)
                _count = Int(completeBytes / UInt64(FitnessSample.recordSize))
            } catch {
                try? h.close()
                return nil
            }
        }
        handle = h
        self.start = start
    }

    private var buffer = Data()
    private static let flushThreshold = 8 * 1024

    func append(_ kind: FitnessSample.Kind, v1: Double, v2: Double? = nil, v3: Double? = nil) {
        let sample = FitnessSample(t: Date().timeIntervalSince(start), kind: kind, v1: v1, v2: v2, v3: v3)
        queue.async { [self] in
            guard !closed, !writeFailed else { return }
            FitnessSample.appendBinary(sample, to: &buffer)
            _count += 1
            if buffer.count >= Self.flushThreshold { flushLocked() }
        }
    }

    private func flushLocked() {
        guard !writeFailed, !buffer.isEmpty else { return }
        let committed = _count - buffer.count / FitnessSample.recordSize
        let offset = UInt64(committed * FitnessSample.recordSize)
        for _ in 0..<2 {
            do {
                try write(handle, buffer)
                buffer.removeAll(keepingCapacity: true)
                return
            } catch {
                do {
                    try handle.truncate(atOffset: offset)
                    try handle.seek(toOffset: offset)
                } catch {
                    break
                }
            }
        }
        _count = committed
        writeFailed = true
    }

    func close() {
        queue.sync {
            guard !closed else { return }
            flushLocked()
            try? handle.close()
            closed = true
        }
    }

    private static let compressChunkSize = 64 * 1024

    func compressedForTransfer() -> URL? {
        queue.sync {
            guard closed, !writeFailed, let inHandle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? inHandle.close() }

            let out = url.deletingPathExtension().appendingPathExtension("lz")
            let tempURL = out.appendingPathExtension("tmp")
            try? FileManager.default.removeItem(at: tempURL)

            guard FileManager.default.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil),
                  let outHandle = try? FileHandle(forWritingTo: tempURL) else {
                try? FileManager.default.removeItem(at: tempURL)
                return url
            }

            var streamError: Error?
            guard let filter = try? OutputFilter(.compress, using: .lzfse, writingTo: { chunk in
                guard let chunk, !chunk.isEmpty else { return }
                do {
                    try outHandle.write(contentsOf: chunk)
                } catch {
                    streamError = error
                }
            }) else {
                try? outHandle.close()
                try? FileManager.default.removeItem(at: tempURL)
                return url
            }

            do {
                while streamError == nil {
                    guard let chunk = try inHandle.read(upToCount: Self.compressChunkSize), !chunk.isEmpty else { break }
                    try filter.write(chunk)
                }
                if streamError == nil { try filter.finalize() }
            } catch {
                streamError = error
            }
            try? outHandle.close()

            guard streamError == nil else {
                try? FileManager.default.removeItem(at: tempURL)
                return url
            }

            try? FileManager.default.removeItem(at: out)
            guard (try? FileManager.default.moveItem(at: tempURL, to: out)) != nil else {
                try? FileManager.default.removeItem(at: tempURL)
                return url
            }
            try? FileManager.default.removeItem(at: url)
            return out
        }
    }

    var failed: Bool { queue.sync { writeFailed } }
    var count: Int { queue.sync { _count } }
}
