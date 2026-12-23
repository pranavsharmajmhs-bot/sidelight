import Foundation

/// Any server that speaks the common chat-completions format, including Google Gemini, and Ollama and LM Studio on this Mac.
public struct OpenAICompatibleProvider: ModelProvider {
    let model: String
    let baseURL: String
    let key: @Sendable () -> String?
    let transport: any HTTPTransport
    public let positionGrid: Double?
    public let dataWarning: String?
    /// The service takes requests without a key.
    let isOpenToAnyone: Bool
    let sendsTools: Bool
    /// How long the model may think, where the service has such a setting.
    let effort: String?

    public init(model: String, baseURL: String, key: @escaping @Sendable () -> String?, positionGrid: Double? = nil,
                dataWarning: String? = nil, isOpenToAnyone: Bool = false, sendsTools: Bool = true, effort: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        self.model = model; self.baseURL = baseURL; self.key = key; self.transport = transport
        self.positionGrid = positionGrid; self.dataWarning = dataWarning
        self.isOpenToAnyone = isOpenToAnyone; self.sendsTools = sendsTools; self.effort = effort
    }

    public static let geminiHost = "generativelanguage.googleapis.com"

    /// Google's Gemini, which costs nothing within its limits while the key's project has no billing.
    public static func gemini(key: @escaping @Sendable () -> String?, transport: any HTTPTransport = URLSessionTransport()) -> Self {
        Self(model: "gemini-helium", baseURL: "https://\(geminiHost)/v1beta/openai", key: key, positionGrid: 1000,
             dataWarning: "On its free plan, Google may use them to improve its products, and people there may see them. Hide anything private first.",
             transport: transport)
    }

    public var destination: String {
        let host = URL(string: baseURL)?.host() ?? baseURL
        return ProviderHTTP.isLoopback(host) ? "a model on this Mac" : host
    }
    public var isLocal: Bool { ProviderHTTP.isLoopback(URL(string: baseURL)?.host() ?? "") }

    func body(for request: ModelRequest) -> JSONValue {
        var tools: [JSONValue] = (ToolCatalog.desktopTools + ToolCatalog.companionTools).map {
            ["type": "function", "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.schema]]
        }
        var instructions = request.instructions
        if let positionGrid {
            tools = tools.map { PositionGrid.reworded($0, grid: positionGrid) }
            instructions = PositionGrid.reworded(instructions, grid: positionGrid)
        }
        var body: JSONValue = [
            "model": .string(model), "stream": true,
            "messages": .array([["role": "system", "content": .string(instructions)]] + request.messages.flatMap(Self.encode)),
        ]
        if sendsTools { body["tools"] = .array(tools) }
        if let effort { body["reasoning_effort"] = .string(effort) }
        return body
    }

    static func encode(_ message: Message) -> [JSONValue] {
        switch message {
        case .user(let parts): return [["role": "user", "content": .array(parts.map(encode))]]
        case .assistant(let turn): return [turn.replay]
        case .toolResults(let results):
            // This format has no images in tool results, so they follow in a user message.
            let replies: [JSONValue] = results.map {
                ["role": "tool", "tool_call_id": .string($0.call.id), "content": .string(($0.isError ? "Error: " : "") + ($0.text.isEmpty ? "OK" : $0.text))]
            }
            let images = results.flatMap(\.images)
            guard !images.isEmpty else { return replies }
            return replies + [["role": "user", "content": .array([["type": "text", "text": "Screenshot requested by the tool call above:"]] + images.map { encode(.image($0)) })]]
        }
    }

    private static func encode(_ part: UserPart) -> JSONValue {
        switch part {
        case .text(let t): ["type": "text", "text": .string(t)]
        case .image(let i): ["type": "image_url", "image_url": ["url": .string("data:\(i.mediaType);base64,\(i.data.base64EncodedString())")]]
        }
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let key = key() ?? ""
                    if key.isEmpty, !isLocal, !isOpenToAnyone { throw ProviderError.missingKey }
                    var http = URLRequest(url: try ProviderHTTP.endpoint(baseURL, path: "/chat/completions"))
                    http.httpMethod = "POST"
                    // A local model can take minutes to load before it sends the first byte.
                    if isLocal { http.timeoutInterval = 600 }
                    http.setValue("application/json", forHTTPHeaderField: "content-type")
                    if !key.isEmpty { http.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
                    http.httpBody = try body(for: request).data()

                    var text = "", finish: String?
                    var calls: [Int: PartialCall] = [:]
                    try await ProviderHTTP.events(http, via: transport) { event in
                        if let message = event["error"]?["message"]?.stringValue { throw ProviderError.rejected(message) }
                        guard let choice = event["choices"]?.arrayValue?.first else { return }
                        finish = choice["finish_reason"]?.stringValue ?? finish
                        if let piece = choice["delta"]?["content"]?.stringValue, !piece.isEmpty {
                            text += piece
                            continuation.yield(.text(piece))
                        }
                        for (offset, call) in (choice["delta"]?["tool_calls"]?.arrayValue ?? []).enumerated() {
                            let i = call["index"]?.intValue ?? offset
                            var entry = calls[i] ?? PartialCall()
                            if let id = call["id"]?.stringValue, !id.isEmpty { entry.id = id }
                            if let name = call["function"]?["name"]?.stringValue, !name.isEmpty { entry.name = name }
                            entry.arguments += call["function"]?["arguments"]?.stringValue ?? ""
                            entry.extra = call["extra_content"] ?? entry.extra
                            calls[i] = entry
                        }
                    }
                    guard let finish else { throw ProviderError.unavailable("The reply ended early.") }
                    continuation.yield(.completed(Self.turn(text: text, calls: calls.keys.sorted().map { calls[$0]! }, finish: finish)))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct PartialCall {
        var id = "", name = "", arguments = ""
        /// Gemini signs its calls here and rejects a history in which the signature is missing.
        var extra: JSONValue?
    }

    private static func turn(text: String, calls: [PartialCall], finish: String) -> ModelTurn {
        let parsed = calls.enumerated().map { i, c in
            ToolCall(id: c.id.isEmpty ? "call_\(i)" : c.id, name: c.name, input: c.arguments.isEmpty ? [:] : try? JSONValue.parse(c.arguments))
        }
        var replay: JSONValue = ["role": "assistant", "content": .string(text)]
        if !parsed.isEmpty {
            replay["tool_calls"] = .array(zip(parsed, calls).map { p, c in
                let arguments = p.input == nil || c.arguments.isEmpty ? "{}" : c.arguments
                var call: JSONValue = ["id": .string(p.id), "type": "function", "function": ["name": .string(p.name), "arguments": .string(arguments)]]
                if let extra = c.extra { call["extra_content"] = extra }
                return call
            })
        }
        let stop: StopReason = switch finish {
        case "length": .truncated
        case "content_filter": .refused
        case "stop", "tool_calls", "function_call": parsed.isEmpty ? .finished : .toolUse
        default: .other(finish)
        }
        return ModelTurn(text: text, calls: parsed, stop: stop, replay: replay)
    }
}
