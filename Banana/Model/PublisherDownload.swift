import Foundation

/// The task's own data delegate counts delivered chunks, including responses without a length.
enum PublisherDownload {
    typealias Response = (Data, HTTPURLResponse)

    static func read(_ request: URLRequest, session: URLSession, limit: Int) async throws -> Response {
        guard ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "") else { throw URLError(.unsupportedURL) }
        let result = AsyncThrowingStream<Response, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = session.dataTask(with: request)
        task.delegate = Receiver(limit: limit, result: result.continuation)
        return try await withTaskCancellationHandler {
            task.resume()
            var iterator = result.stream.makeAsyncIterator()
            guard let value = try await iterator.next() else { throw CancellationError() }
            return value
        } onCancel: { task.cancel() }
    }

    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let result: AsyncThrowingStream<Response, Error>.Continuation
        private let lock = NSLock()
        private var response: HTTPURLResponse?
        private var data = Data()

        init(limit: Int, result: AsyncThrowingStream<Response, Error>.Continuation) {
            self.limit = limit
            self.result = result
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                result.finish(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                result.yield((Data(), http))
                result.finish()
                completionHandler(.cancel)
                return
            }
            guard http.expectedContentLength <= Int64(limit) else {
                result.finish(throwing: URLError(.dataLengthExceedsMaximum))
                completionHandler(.cancel)
                return
            }
            lock.withLock {
                self.response = http
                data.reserveCapacity(max(0, Int(http.expectedContentLength)))
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let fits = lock.withLock {
                guard chunk.count <= limit - data.count else { return false }
                data.append(chunk)
                return true
            }
            if !fits {
                result.finish(throwing: URLError(.dataLengthExceedsMaximum))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { result.finish(throwing: error); return }
            let value = lock.withLock { response.map { (data, $0) } }
            if let value { result.yield(value); result.finish() }
            else { result.finish(throwing: URLError(.badServerResponse)) }
        }
    }
}
