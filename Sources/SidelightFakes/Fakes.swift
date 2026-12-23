import CoreGraphics
import Foundation
import SidelightCore

/// Replays scripted turns. Each reply can inspect the request it answers.
public final class ScriptedModel: ModelProvider, @unchecked Sendable {
    public enum Step: Sendable {
        case say(String)
        case act([ToolCall], progress: String = "")
        case fail(ProviderError)
        /// Streams `text`, then stays open until cancelled.
        case hang(String)
        case turn(ModelTurn)
    }

    public let destination: String
    public let isLocal: Bool
    public let positionGrid: Double?
    public let dataWarning: String?
    private let lock = NSLock()
    private var steps: [Step]
    private var seen: [ModelRequest] = []
    private let pace: Double

    public init(_ steps: [Step], destination: String = "a scripted model", isLocal: Bool = true, pace: Double = 0,
                positionGrid: Double? = nil, dataWarning: String? = nil) {
        self.positionGrid = positionGrid; self.dataWarning = dataWarning
        self.steps = steps; self.destination = destination; self.isLocal = isLocal; self.pace = pace
    }

    public var requests: [ModelRequest] { lock.withLock { seen } }
    public func append(_ step: Step) { lock.withLock { steps.append(step) } }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let step = lock.withLock { () -> Step in
            seen.append(request)
            return steps.isEmpty ? .say("Done.") : steps.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            let task = Task { [pace] in
                func emit(_ text: String, _ wrap: (String) -> ModelEvent) async {
                    for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                        if Task.isCancelled { return }
                        continuation.yield(wrap(word + " "))
                        if pace > 0 { try? await Task.sleep(for: .seconds(pace)) }
                    }
                }
                switch step {
                case .say(let text):
                    await emit(text) { .text($0) }
                    continuation.yield(.completed(ModelTurn(text: text, calls: [], stop: .finished)))
                case .act(let calls, let progress):
                    if !progress.isEmpty { await emit(progress) { .progress($0) } }
                    continuation.yield(.completed(ModelTurn(text: "", calls: calls, stop: .toolUse)))
                case .fail(let error): return continuation.finish(throwing: error)
                case .hang(let text):
                    if !text.isEmpty { await emit(text) { .text($0) } }
                    try? await Task.sleep(for: .seconds(3600))
                case .turn(let turn): continuation.yield(.completed(turn))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public extension ToolCall {
    /// A call with a generated id.
    static func make(_ name: String, _ input: JSONValue = [:]) -> ToolCall {
        ToolCall(id: "call_\(UUID().uuidString.prefix(8))", name: name, input: input)
    }
}

public final class FakeCapturer: ScreenCapturer, @unchecked Sendable {
    public static let main = DisplayInfo(id: 1, name: "Main Display", frame: CGRect(x: 0, y: 0, width: 1000, height: 600), scale: 2, isMain: true)
    public static let left = DisplayInfo(id: 2, name: "Left Display", frame: CGRect(x: -800, y: -100, width: 800, height: 600), scale: 1, isMain: false)

    private let lock = NSLock()
    private var _displays: [DisplayInfo]
    private var _error: CaptureError?
    private var _captures: [(UInt32, CGRect?)] = []
    private let picture: @Sendable (DisplayInfo) -> Data

    public init(displays: [DisplayInfo] = [FakeCapturer.main, FakeCapturer.left], picture: @escaping @Sendable (DisplayInfo) -> Data = { _ in Data([0xFF]) }) {
        _displays = displays; self.picture = picture
    }

    public var error: CaptureError? { get { lock.withLock { _error } } set { lock.withLock { _error = newValue } } }
    public var captures: [(UInt32, CGRect?)] { lock.withLock { _captures } }
    public func setDisplays(_ d: [DisplayInfo]) { lock.withLock { _displays = d } }
    public func displays() async -> [DisplayInfo] { lock.withLock { _displays } }

    /// Pictures are half the display's size in points, so tests can tell pixels from points.
    public func capture(_ display: DisplayInfo, region: CGRect?) async throws -> Screenshot {
        try lock.withLock {
            if let _error { throw _error }
            _captures.append((display.id, region))
        }
        return Screenshot(image: ImageData(data: picture(display), mediaType: "image/jpeg"),
                          size: PixelSize(width: Int(display.frame.width / 2), height: Int(display.frame.height / 2)), display: display)
    }
}

public final class RecordingPoster: EventPoster, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [InputEvent] = []
    private var _pointer = CGPoint(x: 10, y: 10)
    private var _permitted = true
    private var hook: (@Sendable (InputEvent, Int) -> Void)?

    public init() {}
    public var events: [InputEvent] { lock.withLock { _events } }
    public var pointer: CGPoint { lock.withLock { _pointer } }
    public var isPermitted: Bool { get { lock.withLock { _permitted } } set { lock.withLock { _permitted = newValue } } }
    public var typed: String { events.reduce(into: "") { if case .text(let t) = $1 { $0 += t } } }

    /// Called after each event with the running count. Runs with the gate held, so it must not call the gate directly.
    public func onPost(_ hook: @escaping @Sendable (InputEvent, Int) -> Void) { lock.withLock { self.hook = hook } }

    public func post(_ event: InputEvent) throws {
        let (hook, count) = lock.withLock { () -> ((@Sendable (InputEvent, Int) -> Void)?, Int) in
            _events.append(event)
            switch event {
            case .move(let p), .drag(_, let p), .button(_, _, let p, _, _): _pointer = p
            default: break
            }
            return (self.hook, _events.count)
        }
        hook?(event, count)
    }
}

public final class FakeInspector: TargetInspector, @unchecked Sendable {
    public static let button = TargetInfo(appName: "Notes", bundleID: "com.example.notes", role: "AXButton", label: "New Note")
    private let lock = NSLock()
    private var _target: TargetInfo?
    private var _focused: TargetInfo?

    public init(target: TargetInfo? = FakeInspector.button,
                focused: TargetInfo? = TargetInfo(appName: "Notes", bundleID: "com.example.notes", role: "AXTextArea", label: "Body")) {
        _target = target; _focused = focused
    }
    public var target: TargetInfo? { get { lock.withLock { _target } } set { lock.withLock { _target = newValue } } }
    public var focus: TargetInfo? { get { lock.withLock { _focused } } set { lock.withLock { _focused = newValue } } }
    public func target(at point: CGPoint) async -> TargetInfo? { target }
    public func focused() async -> TargetInfo? { focus }
}

public final class FakeAppOpener: AppOpener, @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [String] = []
    public init() {}
    public var opened: [String] { lock.withLock { _opened } }
    public func resolve(_ name: String) async -> TargetInfo? {
        name == "Missing" ? nil : TargetInfo(appName: name, bundleID: "com.example.\(name.lowercased())")
    }
    public func open(_ app: TargetInfo) async throws { lock.withLock { _opened.append(app.appName) } }
}

/// Skips waits but still honours cancellation and lets other tasks run.
public struct InstantClock: SessionClock {
    public init() {}
    public func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        await Task.yield()
    }
}

@MainActor public final class FakeSpeechOutput: SpeechOutput {
    public private(set) var spoken: [String] = []
    public private(set) var stops = 0
    public var isSpeaking = false
    /// Keep "speaking" after a sentence is queued, until stopped.
    public var staysSpeaking = false
    public init() {}
    public func enqueue(_ sentence: String) { spoken.append(sentence); isSpeaking = staysSpeaking }
    public func stop() { stops += 1; isSpeaking = false }
}

@MainActor public final class FakeSpeechInput: SpeechInput {
    public private(set) var starts = 0
    public private(set) var isOpen = false
    public var error: SpeechError?
    private var continuation: AsyncThrowingStream<SpeechEvent, any Error>.Continuation?
    public init() {}
    public func start() async throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        if let error { throw error }
        starts += 1
        isOpen = true
        let (stream, continuation) = AsyncThrowingStream<SpeechEvent, any Error>.makeStream()
        self.continuation = continuation
        return stream
    }
    public func hear(_ text: String) { continuation?.yield(.partial(text)) }
    public func end() { continuation?.finish() }
    public func stop() { isOpen = false; continuation?.finish(); continuation = nil }
}

@MainActor public final class FakePresence: ControlPresence {
    public private(set) var madeWay = 0
    public private(set) var pointer: CGPoint?
    public init() {}
    public func makeWay(for point: CGPoint?) async { madeWay += 1 }
    public func showPointer(at point: CGPoint?, on display: DisplayInfo?) { pointer = point }
}

@MainActor public final class FakeSurface: AnnotationSurface {
    public private(set) var shown: [Annotation] = []
    public init() {}
    public func render(_ annotations: [Annotation]) { shown = annotations }
}
