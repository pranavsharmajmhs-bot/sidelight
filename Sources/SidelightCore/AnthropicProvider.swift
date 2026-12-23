import Foundation

/// Claude through the Messages API, using its computer toolset for screen and input plus this app's own tools.
/// Written against raw HTTP because there is no official Swift SDK.
public struct AnthropicProvider: ModelProvider {
    public struct Settings: Sendable, Equatable {
        public var model: String
        public var effort: String
        public var baseURL: String
        public init(model: String = "claude-opus-5-6", effort: String = "medium", baseURL: String = "https://api.anthropic.com") {
            self.model = model; self.effort = effort; self.baseURL = baseURL
        }
    }

    static let version = "2026-10-21"
    /// Server-side fallback re-runs a declined request on another Claude model inside the same call.
    static let betas = ["server-side-fallback-2026-07-01", "thinking-display-updates-2026-08-18"]
    static let computerToolset = "computer"

    let settings: Settings
    let key: @Sendable () -> String?
    let transport: any HTTPTransport

    public init(settings: Settings, key: @escaping @Sendable () -> String?, transport: any HTTPTransport = URLSessionTransport()) {
        self.settings = settings; self.key = key; self.transport = transport
    }

    public var destination: String { URL(string: settings.baseURL)?.host() ?? settings.baseURL }
    public var isLocal: Bool { ProviderHTTP.isLoopback(destination) }

    /// Fallbacks and progress updates exist on these model families only.
    private var isCurrentGeneration: Bool {
        ["claude-opus-5-5", "claude-opus-5-6", "claude-sonnet-5-5", "claude-sonnet-5-6", "claude-fable-5"].contains { settings.model.hasPrefix($0) }
    }

    func body(for request: ModelRequest) -> JSONValue {
        var tools: [JSONValue] = [[
            "type": "computer_toolset_20260801",
            "configs": ["hold_key": ["enabled": false], "left_mouse_down": ["enabled": false], "left_mouse_up": ["enabled": false]],
        ]]
        tools += ToolCatalog.companionTools.map {
            ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.schema, "eager_input_streaming": true]
        }
        var body: JSONValue = [
            "model": .string(settings.model), "max_tokens": 16_000, "stream": true,
            "system": .string(request.instructions), "tools": .array(tools),
            "messages": .array(request.messages.map(Self.encode)),
            "cache_control": ["type": "ephemeral"],
            "output_config": ["effort": .string(settings.effort)],
        ]
        if isCurrentGeneration {
            body["fallbacks"] = "default"
            body["thinking"] = ["type": "adaptive", "display": "updates"]
        }
        return body
    }

    static func encode(_ message: Message) -> JSONValue {
        switch message {
        case .user(let parts): ["role": "user", "content": .array(parts.map(encode))]
        case .assistant(let turn): ["role": "assistant", "content": turn.replay]
        case .toolResults(let results):
            ["role": "user", "content": .array(results.map { r in
                var content: [JSONValue] = r.text.isEmpty ? [] : [["type": "text", "text": .string(r.text)]]
                content += r.images.map { encode(.image($0)) }
                var block: JSONValue = ["type": "tool_result", "tool_use_id": .string(r.call.id), "content": .array(content)]
                if let toolset = r.call.toolset { block["toolset_name"] = .string(toolset) }
                if r.isError { block["is_error"] = true }
                return block
            })]
        }
    }

    private static func encode(_ part: UserPart) -> JSONValue {
        switch part {
        case .text(let t): ["type": "text", "text": .string(t)]
        case .image(let i):
            ["type": "image", "source": ["type": "base64", "media_type": .string(i.mediaType), "data": .string(i.data.base64EncodedString())]]
        }
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let key = key(), !key.isEmpty else { throw ProviderError.missingKey }
                    var http = URLRequest(url: try ProviderHTTP.endpoint(settings.baseURL, path: "/v1/messages"))
                    http.httpMethod = "POST"
                    http.setValue("application/json", forHTTPHeaderField: "content-type")
                    http.setValue(key, forHTTPHeaderField: "x-api-key")
                    http.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
                    if isCurrentGeneration { http.setValue(Self.betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
                    http.httpBody = try body(for: request).data()
                    var assembler = AnthropicAssembler()
                    try await ProviderHTTP.events(http, via: transport) { event in
                        if let out = try assembler.consume(event) { continuation.yield(out) }
                    }
                    continuation.yield(.completed(try assembler.turn()))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Rebuilds a complete assistant turn from streamed events.
struct AnthropicAssembler {
    private var blocks: [Int: JSONValue] = [:]
    private var partialInput: [Int: String] = [:]
    private var stop: String?
    private var ended = false

    mutating func consume(_ event: JSONValue) throws -> ModelEvent? {
        switch event["type"]?.stringValue {
        case "content_block_start":
            if let i = event["index"]?.intValue, let block = event["content_block"] { blocks[i] = block }
        case "content_block_delta":
            guard let i = event["index"]?.intValue, let delta = event["delta"], blocks[i] != nil else { return nil }
            switch delta["type"]?.stringValue {
            case "text_delta":
                let text = delta["text"]?.stringValue ?? ""
                append(text, to: "text", at: i)
                return text.isEmpty ? nil : .text(text)
            case "thinking_delta":
                let text = delta["thinking"]?.stringValue ?? ""
                append(text, to: "thinking", at: i)
                return text.isEmpty ? nil : .progress(text)
            case "signature_delta": blocks[i]?["signature"] = delta["signature"]
            case "input_json_delta": partialInput[i, default: ""] += delta["partial_json"]?.stringValue ?? ""
            default: break
            }
        case "message_delta": stop = event["delta"]?["stop_reason"]?.stringValue ?? stop
        case "message_stop": ended = true
        case "error":
            let message = event["error"]?["message"]?.stringValue ?? "Unknown error."
            switch event["error"]?["type"]?.stringValue {
            case "overloaded_error", "api_error", "timeout_error": throw ProviderError.unavailable(message)
            case "rate_limit_error": throw ProviderError.rateLimited(retryAfter: nil)
            default: throw ProviderError.rejected(message)
            }
        default: break
        }
        return nil
    }

    private mutating func append(_ text: String, to field: String, at i: Int) {
        let sofar = blocks[i]?[field]?.stringValue ?? ""
        blocks[i]?[field] = .string(sofar + text)
    }

    func turn() throws -> ModelTurn {
        guard ended else { throw ProviderError.unavailable("The reply ended early.") }
        var ordered = blocks.keys.sorted().map { ($0, blocks[$0]!) }
        // Blocks a declined model left before the final fallback marker must be neither run nor replayed.
        if let boundary = ordered.lastIndex(where: { $0.1["type"]?.stringValue == "fallback" }) {
            ordered = ordered.enumerated().filter { $0.offset >= boundary || $0.element.1["type"]?.stringValue == "text" }.map(\.element)
        }
        var content: [JSONValue] = [], calls: [ToolCall] = [], text = ""
        for (i, original) in ordered {
            var block = original
            switch block["type"]?.stringValue {
            case "text":
                let t = block["text"]?.stringValue ?? ""
                if t.isEmpty { continue }
                text += t
            case "tool_use":
                let raw = partialInput[i] ?? ""
                let input = raw.isEmpty ? (block["input"] ?? [:]) : (try? JSONValue.parse(raw))
                block["input"] = input?.objectValue == nil ? [:] : input
                calls.append(ToolCall(id: block["id"]?.stringValue ?? "", name: block["name"]?.stringValue ?? "",
                                      input: input, toolset: block["toolset_name"]?.stringValue))
            default: break
            }
            content.append(block)
        }
        let reason: StopReason = switch stop {
        case "end_turn", "stop_sequence": .finished
        case "tool_use": .toolUse
        case "max_tokens", "model_context_window_exceeded": .truncated
        case "refusal": .refused
        default: .other(stop ?? "none")
        }
        return ModelTurn(text: text, calls: calls, stop: reason, replay: .array(content))
    }
}
