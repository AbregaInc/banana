import BananaIMessage
import BananaWhatsApp
import Foundation
import LocalMessageDraft

let usage = """
messaging-spike imessage chats | watch | history THREAD | draft THREAD | send THREAD
messaging-spike whatsapp pair | watch | checkpoint | changes CHECKPOINT | chats | history JID | draft JID | send JID
For send, supply the reviewed draft on standard input. Set WACLI to the absolute wacli executable path.
"""
func writeLine(_ data: Data) {
    try? FileHandle.standardOutput.write(contentsOf: data + Data([10]))
}

func draft() throws -> String {
    let data = (try FileHandle.standardInput.readToEnd()) ?? Data()
    guard let text = String(data: data, encoding: .utf8) else {
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
    return text
}

func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--help"] || args.isEmpty { print(usage); return }
    let root = ProcessInfo.processInfo.environment["BANANA_MESSAGING_SPIKE_DIR"].map { URL(filePath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "Banana Messaging Spike")
    guard args.count >= 2 else { throw SpikeError.usage }
    let verb = args[1]
    let count = ["send", "history", "draft", "changes"].contains(verb) ? 3 : 2
    guard args.count == count else { throw SpikeError.usage }
    switch args[0] {
    case "imessage":
        guard ["watch", "chats", "history", "draft", "send"].contains(verb) else { throw SpikeError.usage }
        let module = try IMessageModule(stateDirectory: root.appending(path: "iMessage"))
        do {
            switch verb {
            case "chats": writeLine(try await module.conversations())
            case "draft":
                let data = try await module.history(thread: args[2])
                print(try await DraftContext(source: .iMessage, thread: args[2], data: data).draft())
            case "history": writeLine(try await module.history(thread: args[2]))
            case "send": writeLine(try await module.send(thread: args[2], text: draft()))
            default:
                try await module.watch { writeLine($0) }
                while !Task.isCancelled { try await Task.sleep(for: .seconds(3600)) }
            }
        } catch {
            try? await module.close()
            throw error
        }
        try await module.close()
    case "whatsapp":
        guard let path = ProcessInfo.processInfo.environment["WACLI"], path.hasPrefix("/") else {
            throw SpikeError.missingWacli
        }
        let store = root.appending(path: "WhatsApp")
        let module = WhatsAppModule(executable: URL(filePath: path), store: store)
        let action: WhatsAppAction
        switch verb {
        case "checkpoint": action = .changes(checkpoint: nil)
        case "changes": action = .changes(checkpoint: args[2])
        case "pair": action = .pair
        case "watch": action = .sync
        case "chats": action = .conversations
        case "draft", "history": action = .history(args[2])
        case "send": action = try .send(args[2], draft())
        default: throw SpikeError.usage
        }
        let process = try module.process(for: action)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if verb == "draft" {
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = (try pipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
            print(try await DraftContext(source: .whatsApp, thread: args[2], data: data).draft())
            return
        }
        try process.run()
        process.waitUntilExit()
        exit(process.terminationStatus)
    default: throw SpikeError.usage
    }
}

enum SpikeError: Error { case usage, missingWacli }

do { try await run() }
catch {
    try? FileHandle.standardError.write(contentsOf: Data("\(error)\n\(usage)\n".utf8))
    exit(1)
}
