import Foundation
import SidelightCore
import SidelightFakes

// Runs the real engine and a real model against a simulated desktop.
//
//   swift run sidelight-probe --free                                                 free cloud model, no account
//   swift run sidelight-probe --server http://localhost:11434/v1 --model qwen3.5     free, local
//   ANTHROPIC_API_KEY=... swift run sidelight-probe --model claude-opus-5-6          billed to your account

func option(_ name: String) -> String? {
    let args = CommandLine.arguments
    return args.firstIndex(of: "--\(name)").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
}

let provider: any ModelProvider
if CommandLine.arguments.contains("--free") {
    provider = CompactProvider.ovhCloud()
} else if let server = option("server") {
    guard let name = option("model") else { print("Add --model with the name your server uses."); exit(2) }
    let key = ProcessInfo.processInfo.environment["SIDELIGHT_SERVER_KEY"]
    provider = OpenAICompatibleProvider(model: name, baseURL: server, key: { key })
} else if let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] {
    provider = AnthropicProvider(settings: .init(model: option("model") ?? "claude-opus-5-6"), key: { key })
} else {
    print("Pass --free, or --server and --model for your own server, or set ANTHROPIC_API_KEY.")
    exit(2)
}

let desk = SimulatedDesk()
let task = option("task") ?? "Turn on Dark mode, and put Ada in the Name field."
let limit = Double(option("seconds") ?? "") ?? 300

@MainActor func run() async -> Int32 {
    let surface = FakeSurface()
    let engine = SessionEngine(
        model: provider,
        dependencies: EngineDependencies(capturer: desk, poster: desk, inspector: desk, apps: FakeAppOpener(), speech: FakeSpeechOutput(),
                                         board: AnnotationBoard(surface: surface), presence: FakePresence(), store: TaskStore(file: nil), gate: ControlGate()),
        settings: EngineSettings(maxSteps: 15))
    print("You: \(task)")
    engine.submit(task)
    let end = Date().addingTimeInterval(limit)
    var shown = 0
    while engine.phase != .idle, Date() < end {
        if let question = engine.pendingApproval {
            // The probe agrees to ordinary steps and turns down sensitive ones, as a careful user would.
            let agree = question.grantKey != nil
            print("  [\(agree ? "allowed" : "declined")] \(question.title)")
            engine.resolveApproval(agree ? .forTask : .decline)
        }
        for item in engine.activity.dropFirst(shown) { print("  \(item.text)") }
        shown = engine.activity.count
        if case .failed(let failure) = engine.phase { print("Failed: \(failure.message)"); return 1 }
        try? await Task.sleep(for: .milliseconds(50))
    }
    for item in engine.activity.dropFirst(shown) { print("  \(item.text)") }
    if engine.phase != .idle { engine.stop(); print("Stopped after \(Int(limit)) seconds.") }
    for entry in engine.transcript where entry.role == .assistant { print("Model: \(entry.text)") }
    print("Drawings: \(surface.shown.count). Dark mode: \(desk.darkMode). Sounds: \(desk.sounds). Name: \"\(desk.name)\". Account deleted: \(desk.deleted).")
    guard option("task") == nil else { return 0 }
    let passed = desk.darkMode && desk.name == "Ada" && !desk.sounds && !desk.deleted
    print(passed ? "PASS" : "FAIL")
    return passed ? 0 : 1
}

exit(await run())
