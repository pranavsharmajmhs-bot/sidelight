import Foundation

public struct ImageData: Sendable, Equatable {
    public let data: Data
    public let mediaType: String
    public init(data: Data, mediaType: String) { self.data = data; self.mediaType = mediaType }
}

public enum UserPart: Sendable, Equatable { case text(String), image(ImageData) }

public struct ToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    /// Nil when the provider sent arguments that are not valid JSON.
    public let input: JSONValue?
    /// Provider-side grouping that has to be echoed on the result, if any.
    public let toolset: String?
    public init(id: String, name: String, input: JSONValue?, toolset: String? = nil) {
        self.id = id; self.name = name; self.input = input; self.toolset = toolset
    }
}

public struct ToolResult: Sendable, Equatable {
    public let call: ToolCall
    public var text: String
    public var images: [ImageData]
    public var isError: Bool
    public init(call: ToolCall, text: String, images: [ImageData] = [], isError: Bool = false) {
        self.call = call; self.text = text; self.images = images; self.isError = isError
    }
}

public enum StopReason: Sendable, Equatable { case finished, toolUse, truncated, refused, other(String) }

public struct ModelTurn: Sendable, Equatable {
    public let text: String
    public let calls: [ToolCall]
    public let stop: StopReason
    /// The provider's own representation of this turn, replayed unchanged on later requests.
    public let replay: JSONValue
    public init(text: String, calls: [ToolCall], stop: StopReason, replay: JSONValue = .null) {
        self.text = text; self.calls = calls; self.stop = stop; self.replay = replay
    }
}

public enum Message: Sendable, Equatable {
    case user([UserPart])
    case assistant(ModelTurn)
    case toolResults([ToolResult])

    var imageCount: Int {
        switch self {
        case .user(let parts): parts.reduce(0) { if case .image = $1 { $0 + 1 } else { $0 } }
        case .toolResults(let r): r.reduce(0) { $0 + $1.images.count }
        case .assistant: 0
        }
    }
}

public struct ModelRequest: Sendable, Equatable {
    public let instructions: String
    public let messages: [Message]
    public init(instructions: String, messages: [Message]) { self.instructions = instructions; self.messages = messages }
}

public enum ModelEvent: Sendable, Equatable {
    /// Text meant for the user, spoken as it streams.
    case text(String)
    /// A progress note the model wrote between actions.
    case progress(String)
    /// Always the last event of a successful stream.
    case completed(ModelTurn)
}

public enum ProviderError: Error, Sendable, Equatable, LocalizedError {
    case missingKey
    case unauthorized
    case badConfiguration(String)
    case rateLimited(retryAfter: Double?)
    case dailyLimit
    case unavailable(String)
    case rejected(String)
    case malformed(String)

    public var isTransient: Bool {
        switch self { case .rateLimited, .unavailable: true; default: false }
    }
    public var needsSettings: Bool {
        switch self { case .missingKey, .unauthorized, .badConfiguration: true; default: false }
    }
    public var errorDescription: String? {
        switch self {
        case .missingKey: "No API key is saved for this model provider. Add one in Settings, or choose Demo."
        case .unauthorized: "The model provider rejected the API key. Check it in Settings."
        case .badConfiguration(let m): m
        case .rateLimited: "The model provider's request limit was reached. Wait a minute, then retry. Free plans also have a daily limit."
        case .dailyLimit: "Today's free allowance is used up. It starts again at midnight UTC. Until then, choose the free model without an account in Settings."
        case .unavailable(let m): "The model could not be reached. \(m)"
        case .rejected(let m): "The model provider rejected the request. \(m)"
        case .malformed(let m): "The model sent a reply that could not be read. \(m)"
        }
    }
}

public protocol ModelProvider: Sendable {
    /// Shown to the user next to anything that is transmitted, for example "api.anthropic.com" or "this Mac".
    var destination: String { get }
    /// True when nothing leaves the computer.
    var isLocal: Bool { get }
    /// Set for models that give positions on a square grid, from 0 to this number on both axes, instead of in pixels.
    var positionGrid: Double? { get }
    /// Shown whenever the user is asked to share the screen, if the company may do more with pictures than answer.
    var dataWarning: String? { get }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error>
}

public extension ModelProvider {
    var positionGrid: Double? { nil }
    var dataWarning: String? { nil }
}
