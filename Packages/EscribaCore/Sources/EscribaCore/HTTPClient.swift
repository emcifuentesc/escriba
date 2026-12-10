import Foundation
import Synchronization

public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let body: AsyncThrowingStream<Data, any Error>

    public init(statusCode: Int, body: AsyncThrowingStream<Data, any Error>) {
        self.statusCode = statusCode
        self.body = body
    }
}

/// A GET that streams the body, so the model provisioner can be tested without a network.
public protocol HTTPClient: Sendable {
    /// With `offset`, asks for the bytes from `offset` to the end (an HTTP Range request). The server may ignore it and
    /// answer 200 with the whole body.
    func get(_ url: URL, fromByte offset: Int64?) async throws -> HTTPResponse
}

/// Streams with a data delegate. `URLSession.bytes(for:)` hands over one byte at a time, which is several times
/// slower than the network for a 485 MB bundle.
public struct URLSessionHTTPClient: HTTPClient {
    public init() {}

    public func get(_ url: URL, fromByte offset: Int64?) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        if let offset {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let delegate = StreamingDelegate()
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        session.finishTasksAndInvalidate()
        let statusCode = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task, onResponse: continuation)
            }
        } onCancel: {
            task.cancel()
        }
        return HTTPResponse(statusCode: statusCode, body: delegate.body)
    }
}

private final class StreamingDelegate: NSObject, URLSessionDataDelegate, Sendable {
    let body: AsyncThrowingStream<Data, any Error>
    private let bodyContinuation: AsyncThrowingStream<Data, any Error>.Continuation
    private let onResponse = Mutex<CheckedContinuation<Int, any Error>?>(nil)

    override init() {
        (body, bodyContinuation) = AsyncThrowingStream.makeStream()
    }

    func start(_ task: URLSessionDataTask, onResponse continuation: CheckedContinuation<Int, any Error>) {
        onResponse.withLock { $0 = continuation }
        bodyContinuation.onTermination = { _ in task.cancel() }
        task.resume()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        onResponse.withLock { $0.take() }?.resume(returning: statusCode)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        bodyContinuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            onResponse.withLock { $0.take() }?.resume(throwing: error)
            bodyContinuation.finish(throwing: error)
        } else {
            bodyContinuation.finish()
        }
    }
}
