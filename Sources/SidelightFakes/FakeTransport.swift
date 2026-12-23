import Foundation
import SidelightCore

/// Answers HTTP requests from memory and keeps what was sent.
public final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private let status: Int
    private let retryAfter: Double?
    private let lines: [String]

    public init(status: Int = 200, retryAfter: Double? = nil, lines: [String]) {
        self.status = status; self.retryAfter = retryAfter; self.lines = lines
    }
    public var requests: [URLRequest] { lock.withLock { _requests } }

    public func send(_ request: URLRequest) async throws -> HTTPReply {
        lock.withLock { _requests.append(request) }
        let lines = lines
        return HTTPReply(status: status, retryAfter: retryAfter, lines: AsyncThrowingStream { c in
            lines.forEach { c.yield($0) }
            c.finish()
        })
    }
}
