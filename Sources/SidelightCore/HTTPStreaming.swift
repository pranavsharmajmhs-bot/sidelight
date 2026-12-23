import Foundation

public struct HTTPReply: Sendable {
    public let status: Int
    public let retryAfter: Double?
    public let lines: AsyncThrowingStream<String, any Error>
    public init(status: Int, retryAfter: Double? = nil, lines: AsyncThrowingStream<String, any Error>) {
        self.status = status; self.retryAfter = retryAfter; self.lines = lines
    }
}

/// The only route from the core to the network. Tests replace it.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPReply
}

public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate {
    private let configuration: URLSessionConfiguration = {
        // Ephemeral: no cookies, no credential store and no cached replies on disk.
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 600
        c.waitsForConnectivity = false
        return c
    }()

    public override init() { super.init() }

    public func send(_ request: URLRequest) async throws -> HTTPReply {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.unavailable("No HTTP response.") }
        let lines = AsyncThrowingStream<String, any Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel(); bytes.task.cancel() }
        }
        return HTTPReply(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init), lines: lines)
    }

    /// Redirects are refused: following one could hand the API key or a screenshot to another host.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? { nil }
}

enum ProviderHTTP {
    /// Requires https, except for a server on this Mac.
    static func endpoint(_ base: String, path: String) throws -> URL {
        let trimmed = base.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + path), let host = url.host(), !host.isEmpty else {
            throw ProviderError.badConfiguration("The model server address is not a valid URL.")
        }
        guard url.scheme == "https" || (url.scheme == "http" && isLoopback(host)) else {
            throw ProviderError.badConfiguration("Use an https address. Plain http is only allowed for a server on this Mac.")
        }
        return url
    }

    static func isLoopback(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) }

    /// Sends the request and returns the `data:` payloads of the event stream.
    static func events(_ request: URLRequest, via transport: any HTTPTransport,
                       _ handle: (JSONValue) throws -> Void) async throws {
        let reply: HTTPReply
        do { reply = try await transport.send(request) }
        catch let error as URLError where error.code != .cancelled { throw ProviderError.unavailable(error.localizedDescription) }
        guard reply.status == 200 else {
            var body = ""
            for try await line in reply.lines where body.count < 4_000 { body += line }
            throw failure(status: reply.status, retryAfter: reply.retryAfter, body: body)
        }
        do {
            for try await line in reply.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { return }
                guard let value = try? JSONValue.parse(payload) else { throw ProviderError.malformed("Unreadable stream event.") }
                try handle(value)
            }
        } catch let error as URLError where error.code != .cancelled {
            throw ProviderError.unavailable(error.localizedDescription)
        }
    }

    static func failure(status: Int, retryAfter: Double?, body: String) -> ProviderError {
        let reply = try? JSONValue.parse(body)
        let first = reply?.arrayValue?.first ?? reply   // Google wraps its errors in a list.
        let error = first?["error"] ?? first?["errors"]?.arrayValue?.first   // Cloudflare sends a list of errors.
        let message = String((error?["message"]?.stringValue ?? error?.stringValue ?? first?["message"]?.stringValue ?? "HTTP \(status).").prefix(300))
        switch status {
        case 401, 403: return .unauthorized
        case 400 where message.localizedCaseInsensitiveContains("valid API key"): return .unauthorized
        case 429 where body.localizedCaseInsensitiveContains("daily free allocation"): return .dailyLimit
        case 429: return .rateLimited(retryAfter: retryAfter)
        case 300..<400: return .badConfiguration("The model server tried to redirect to another address, which Sidelight does not follow.")
        case 408, 500...599: return .unavailable(message)
        default: return .rejected(message)
        }
    }
}
