import CoreGraphics
import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

/// The real engine wired to fakes.
@MainActor final class Harness {
    let model: ScriptedModel
    let capturer = FakeCapturer()
    let poster = RecordingPoster()
    let inspector = FakeInspector()
    let apps = FakeAppOpener()
    let speech = FakeSpeechOutput()
    let surface = FakeSurface()
    let presence = FakePresence()
    let store = TaskStore(file: nil)
    let gate = ControlGate()
    let engine: SessionEngine

    init(_ steps: [ScriptedModel.Step], settings: EngineSettings = EngineSettings(screenAccess: .always), local: Bool = true,
         positionGrid: Double? = nil, dataWarning: String? = nil) {
        model = ScriptedModel(steps, isLocal: local, positionGrid: positionGrid, dataWarning: dataWarning)
        engine = SessionEngine(model: model, dependencies: EngineDependencies(
            capturer: capturer, poster: poster, inspector: inspector, apps: apps, speech: speech,
            board: AnnotationBoard(surface: surface), presence: presence, store: store, gate: gate, clock: InstantClock()
        ), settings: settings)
    }

    /// Waits for a condition, and fails the test with a readable message if it never holds.
    func until(_ what: String, seconds: Double = 5, _ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(what). Phase: \(engine.phase)", sourceLocation: location)
                return
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func idle(at location: SourceLocation = #_sourceLocation) async { await until("idle", { engine.phase == .idle }, at: location) }

    /// Waits for a question and answers it.
    func answer(_ decision: ApprovalDecision, at location: SourceLocation = #_sourceLocation) async -> SidelightCore.Confirmation? {
        await until("a question", { engine.pendingApproval != nil }, at: location)
        let question = engine.pendingApproval
        engine.resolveApproval(decision)
        return question
    }

    /// Tool results in the nth request the model received.
    func results(inRequest n: Int) -> [ToolResult] {
        guard model.requests.indices.contains(n), case .toolResults(let r)? = model.requests[n].messages.last(where: { if case .toolResults = $0 { true } else { false } }) else { return [] }
        return r
    }

    var buttonBalance: Int {
        poster.events.reduce(0) { if case .button(_, let down, _, _, _) = $1 { $0 + (down ? 1 : -1) } else { $0 } }
    }
}

extension ToolCall {
    static let look = ToolCall.make("screenshot")
    static func click(_ x: Int, _ y: Int) -> ToolCall { .make("left_click", ["coordinate": [.number(Double(x)), .number(Double(y))]]) }
    static func type(_ text: String) -> ToolCall { .make("type", ["text": .string(text)]) }
}
