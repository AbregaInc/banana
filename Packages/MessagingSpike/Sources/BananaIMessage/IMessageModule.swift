#if SWIFT_PACKAGE || BANANA_FEATURE_IMESSAGE
import Foundation
import IMessage

public enum IMessageFailure: Error {
    case unknownConversation
    case emptyReply
    case sendUnconfirmed
}

public final class IMessageModule {
    private let api: PlatformAPI

    public init(stateDirectory: URL) throws {
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        IMessageHost.bootstrapWithOptions(dataDirPath: stateDirectory.path(percentEncoded: false), verbose: false, useSecondaryInstance: true)
        api = try PlatformAPI(accountID: "default")
    }

    public func conversations() async throws -> Data {
        let page = try await api.getThreads(folderName: "normal", pagination: nil)
        return try JSONSerialization.data(withJSONObject: page.jsonObject)
    }

    public func history(thread: String) async throws -> Data {
        let page = try await api.getMessages(threadID: thread, pagination: nil)
        return try JSONSerialization.data(withJSONObject: page.jsonObject)
    }

    public func watch(_ receive: @escaping @Sendable (Data) -> Void) async throws {
        api.subscribeToEvents { events in
            receive(try JSONSerialization.data(withJSONObject: events.map { $0.jsonObject() }))
        }
        try await api.startEventWatchingFromCurrentState()
    }

    static func validateReply(thread: String, resolvedID: String?, text: String) throws {
        guard !thread.isEmpty, thread == resolvedID else { throw IMessageFailure.unknownConversation }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw IMessageFailure.emptyReply }
    }

    public func send(thread: String, text: String) async throws -> Data {
        let resolved = try await api.getThread(threadID: thread)
        try Self.validateReply(thread: thread, resolvedID: resolved?.id, text: text)
        let result = try await api.sendMessage(threadID: thread, text: text, filePath: nil, quotedMessageID: nil)
        switch result {
        case .boolean(false): throw IMessageFailure.sendUnconfirmed
        case let .messages(messages) where messages.isEmpty: throw IMessageFailure.sendUnconfirmed
        default: return try JSONSerialization.data(withJSONObject: result.jsonValue, options: .fragmentsAllowed)
        }
    }

    public func close() async throws {
        try await api.dispose()
    }
}
#endif
