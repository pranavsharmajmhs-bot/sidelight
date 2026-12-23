import Foundation

/// Keeps a language model from being loaded on a Mac that is too small for it. A useful one takes 6 GB of memory or
/// more, which on an 8 GB Mac pushes everything else out and makes the whole computer stall.
public struct LocalModelGuard: ModelProvider {
    public static let comfortableMemory: UInt64 = 16 * 1_073_741_824

    private let wrapped: any ModelProvider
    private let memory: UInt64
    private let allowed: Bool

    public init(_ wrapped: any ModelProvider, memory: UInt64 = ProcessInfo.processInfo.physicalMemory, allowed: Bool) {
        self.wrapped = wrapped; self.memory = memory; self.allowed = allowed
    }

    public static func isTooSmall(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool { memory < comfortableMemory }

    public var destination: String { wrapped.destination }
    public var isLocal: Bool { wrapped.isLocal }
    public var positionGrid: Double? { wrapped.positionGrid }
    public var dataWarning: String? { wrapped.dataWarning }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        guard wrapped.isLocal, Self.isTooSmall(memory: memory), !allowed else { return wrapped.stream(request) }
        return AsyncThrowingStream {
            $0.finish(throwing: ProviderError.badConfiguration(
                "This Mac has \(memory / 1_073_741_824) GB of memory, and running a model on it could make it freeze. Choose a cloud model in Settings."))
        }
    }
}
