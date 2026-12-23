import CoreGraphics
import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

private func collect(_ s: AsyncThrowingStream<ModelEvent, any Error>) async throws -> [ModelEvent] {
    var out: [ModelEvent] = []
    for try await e in s { out.append(e) }
    return out
}
private func sent(_ t: FakeTransport) throws -> JSONValue { try JSONValue.parse(try #require(t.requests.first?.httpBody)) }
private let hello = ModelRequest(instructions: "sys", messages: [.user([.text("hi")])])

@Suite struct AnthropicTests {
    private let stream = [
        "event: message_start", #"data: {"type":"message_start","message":{"id":"m"}}"#,
        #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Opening it."}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"SIG"}}"#,
        #"data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"left_click","toolset_name":"computer","input":{}}}"#,
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"coordinate\":[1"}}"#,
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"0,20]}"}}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"data: {"type":"message_stop"}"#,
    ]
    private func provider(_ t: FakeTransport, model: String = "claude-opus-5-6", base: String = "https://api.anthropic.com") -> AnthropicProvider {
        AnthropicProvider(settings: .init(model: model, baseURL: base), key: { "test-key" }, transport: t)
    }

    @Test func streamsAndRebuildsATurn() async throws {
        let events = try await collect(provider(FakeTransport(lines: stream)).stream(hello))
        #expect(events.first == .progress("Opening it."))
        guard case .completed(let turn)? = events.last else { Issue.record("no turn"); return }
        #expect(turn.stop == .toolUse)
        #expect(turn.calls == [ToolCall(id: "t1", name: "left_click", input: ["coordinate": [10, 20]], toolset: "computer")])
        #expect(turn.replay.arrayValue?[0]["signature"] == "SIG", "reasoning is replayed with its signature")

        let encoded = AnthropicProvider.encode(.toolResults([ToolResult(call: turn.calls[0], text: "OK")]))
        #expect(encoded["content"]?.arrayValue?[0]["toolset_name"] == "computer")
    }

    @Test func requestShape() async throws {
        let t = FakeTransport(lines: stream)
        _ = try await collect(provider(t).stream(hello))
        let body = try sent(t)
        #expect(body["tools"]?.arrayValue?.first?["type"] == "computer_toolset_20260801")
        #expect(body["fallbacks"] == "default")
        #expect(t.requests[0].value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(t.requests[0].value(forHTTPHeaderField: "anthropic-beta")?.contains("server-side-fallback") == true)
        #expect(!String(decoding: t.requests[0].httpBody!, as: UTF8.self).contains("test-key"))

        let haiku = FakeTransport(lines: stream)
        _ = try await collect(provider(haiku, model: "claude-haiku-5-5").stream(hello))
        #expect(try sent(haiku)["fallbacks"] == nil)
    }

    @Test func callsFromADeclinedModelAreDropped() throws {
        var a = AnthropicAssembler()
        for line in [
            #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"old","name":"screenshot","input":{}}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"b"}}}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"new","name":"screenshot","input":{}}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"{"type":"message_stop"}"#,
        ] { _ = try a.consume(JSONValue.parse(line)) }
        let turn = try a.turn()
        #expect(turn.calls.map(\.id) == ["new"])
        #expect(turn.replay.arrayValue?.count == 2)
    }

    @Test func aStreamThatStopsHalfwayIsAnError() async {
        await #expect(throws: ProviderError.unavailable("The reply ended early.")) {
            try await collect(provider(FakeTransport(lines: Array(stream.dropLast()))).stream(hello))
        }
    }

    @Test(arguments: [(401, ProviderError.unauthorized), (429, .rateLimited(retryAfter: 7)), (529, .unavailable("Busy")), (400, .rejected("Busy"))])
    func statusCodes(status: Int, expected: ProviderError) async {
        let t = FakeTransport(status: status, retryAfter: 7, lines: [#"{"error":{"message":"Busy"}}"#])
        await #expect(throws: expected) { try await collect(provider(t).stream(hello)) }
    }

    @Test func keysAreNeverSentOverPlainHTTP() async {
        let t = FakeTransport(lines: stream)
        await #expect(throws: ProviderError.self) { try await collect(provider(t, base: "http://example.com").stream(hello)) }
        #expect(t.requests.isEmpty)
    }
}

@Suite struct OpenAICompatibleTests {
    private let stream = [
        #"data: {"choices":[{"delta":{"content":"Sure. "}}]}"#,
        #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"type","arguments":"{\"te"}}]}}]}"#,
        #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"xt\":\"hi\"}"}}]}}]}"#,
        #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#, "data: [DONE]",
    ]

    @Test func streamsToolCalls() async throws {
        let t = FakeTransport(lines: stream)
        let p = OpenAICompatibleProvider(model: "m", baseURL: "http://localhost:11434/v1", key: { nil }, transport: t)
        #expect(p.isLocal && p.destination == "a model on this Mac")
        guard case .completed(let turn)? = try await collect(p.stream(hello)).last else { Issue.record("no turn"); return }
        #expect(turn.calls == [ToolCall(id: "c1", name: "type", input: ["text": "hi"])])
        #expect(turn.replay["tool_calls"]?.arrayValue?.count == 1)
        #expect(t.requests[0].value(forHTTPHeaderField: "authorization") == nil)
    }

    @Test func picturesFollowToolResultsAsAUserMessage() {
        let shot = ToolResult(call: ToolCall(id: "a", name: "screenshot", input: [:]), text: "Main", images: [ImageData(data: Data([1]), mediaType: "image/jpeg")])
        let other = ToolResult(call: ToolCall(id: "b", name: "wait", input: [:]), text: "OK")
        #expect(OpenAICompatibleProvider.encode(.toolResults([shot, other])).map { $0["role"] } == ["tool", "tool", "user"])
    }

    @Test func remoteServersNeedAKey() async {
        let p = OpenAICompatibleProvider(model: "m", baseURL: "https://example.com/v1", key: { nil }, transport: FakeTransport(lines: []))
        await #expect(throws: ProviderError.missingKey) { try await collect(p.stream(hello)) }
    }
}

@Suite struct FreeCloudTests {
    @Test func needsNoKeyAndSendsNone() async throws {
        let t = FakeTransport(lines: [#"data: {"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}"#, "data: [DONE]"])
        let p = CompactProvider.ovhCloud(transport: t)
        _ = try await collect(p.stream(hello))
        #expect(!p.isLocal && t.requests.count == 1)
        #expect(t.requests[0].value(forHTTPHeaderField: "authorization") == nil)
        #expect(t.requests[0].url?.scheme == "https")
    }

    @Test func cloudflareUsesTheAccountAndItsKey() async throws {
        let id = "0123456789abcdef0123456789abcdef"
        let t = FakeTransport(lines: [#"data: {"choices":[{"delta":{"content":"say Hi"},"finish_reason":"stop"}]}"#])
        let p = CompactProvider.cloudflare(account: "https://dash.cloudflare.com/\(id)/ai", key: { "k" }, transport: t)
        _ = try await collect(p.stream(hello))
        #expect(p.positionGrid == 1000 && p.destination == CompactProvider.cloudflareHost)
        #expect(t.requests[0].url?.absoluteString == "https://api.cloudflare.com/client/v4/accounts/\(id)/ai/v1/chat/completions")
        #expect(t.requests[0].value(forHTTPHeaderField: "authorization") == "Bearer k")
        #expect(CompactProvider.accountID(in: " \(id)\n") == id && CompactProvider.accountID(in: id + "0") == nil && CompactProvider.accountID(in: "") == nil)
    }

    @Test func aSpentDailyAllowanceIsNotRetried() async {
        let t = FakeTransport(status: 429, retryAfter: 7, lines: [#"{"errors":[{"code":3036,"message":"You have used up your daily free allocation of 10,000 neurons."}]}"#])
        let p = CompactProvider.cloudflare(account: "0123456789abcdef0123456789abcdef", key: { "k" }, transport: t)
        await #expect(throws: ProviderError.dailyLimit) { try await collect(p.stream(hello)) }
        #expect(!ProviderError.dailyLimit.isTransient)
    }

    private let long = String(repeating: "x", count: 300)

    @Test func staysWithinTheServicesLimit() throws {
        let p = CompactProvider.ovhCloud()
        let picture = ImageData(data: Data([1]), mediaType: "image/jpeg")
        var messages: [Message] = [.user([.text(ToolCatalog.contextPrefix + " Notes: " + long + long), .text("Tidy up")])]
        for i in 0..<30 {
            let call = ToolCall(id: "a", name: "left_click", input: ["coordinate": [.number(Double(i)), 5]])
            messages += [.assistant(ModelTurn(text: "", calls: [call], stop: .toolUse)), .toolResults([ToolResult(call: call, text: long, images: [picture], isError: i == 28)])]
        }
        let request = try p.prompt(for: messages)
        guard case .user(let parts) = request.messages[0], case .text(let text) = parts[0] else { Issue.record("no text"); return }
        #expect(request.instructions.utf8.count + text.utf8.count <= 960)
        #expect(text.contains("User: Tidy up") && text.contains("Did: click 29 5") && text.contains("Failed: click 28 5"))
        #expect(!text.contains("Notes:") && parts.count == 2)
        #expect(throws: ProviderError.self) { try p.prompt(for: [.user([.text(long + long)])]) }
    }

    @Test func addedWordsKeepTheTaskInView() throws {
        let queued = ToolCatalog.queuedTaskPrefix + "Tidy up"
        let messages: [Message] = [.user([.text(ToolCatalog.contextPrefix), .text(queued)]),
                                   .user([.text(ToolCatalog.additionPrefix + "only today"), .text(ToolCatalog.additionPrefix + "and quietly")])]
        guard case .user(let parts) = try CompactProvider.ovhCloud().prompt(for: messages).messages[0], case .text(let text) = parts[0] else { return }
        #expect(text.contains(queued) && text.contains("only today") && text.contains("and quietly") && text.contains("End with: done"))
    }

    @Test func oldPicturesAreNotSentAgain() throws {
        let call = ToolCall(id: "a", name: "screenshot", input: [:])
        let shot = ToolResult(call: call, text: "", images: [ImageData(data: Data([1]), mediaType: "image/jpeg")])
        let request = try CompactProvider.ovhCloud().prompt(for: [.user([.text("One")]), .toolResults([shot]), .user([.text("Two")])])
        #expect(request.messages[0].imageCount == 0)
    }

    @Test func commandsBecomeToolCalls() {
        func turn(_ text: String, queued: Bool = false) -> ModelTurn { CompactProvider.turn(from: ModelTurn(text: text, calls: [], stop: .finished), isQueued: queued) }
        let t = turn("say On it.\nclick 500 250\n2. type Hello, world\nkey cmd+s\nscroll down 10 20\nlabel 5 6 The \"search\" field\nbox 1 2 3 4\nlook")
        #expect(t.text == "On it." && t.stop == .toolUse)
        #expect(t.calls.map(\.name) == ["left_click", "type", "key", "scroll", "draw_label", "draw_box", "screenshot"])
        #expect(t.calls[0].input == ["coordinate": [500, 250]] && t.calls[1].input == ["text": "Hello, world"])
        #expect(t.calls[4].input?["text"] == "The \"search\" field")
        for call in t.calls { #expect(throws: Never.self) { try ActionParser.parse(name: call.name, input: call.input!) } }
        #expect(turn("Paris is the capital.") == ModelTurn(text: "Paris is the capital.", calls: [], stop: .finished))
        #expect(turn("rm -rf /\nformat disk").calls.isEmpty)
        // Nothing is planned for a screen that has not been seen, and success is not claimed ahead of the result.
        #expect(turn("look\nclick 1 2").calls.map(\.name) == ["screenshot"])
        #expect(turn("open Notes\nclick 1 2\ntype x").calls.map(\.name) == ["open_app"])
        #expect(turn("click 1 2\ndone Sent", queued: true).calls.map(\.name) == ["left_click"])
        // Pointing something out ends the task, and is never silent.
        let pointed = turn("box 1 2 3 4\nlabel 1 2 Here")
        #expect(pointed.calls.map(\.name) == ["draw_box", "draw_label", "finish_task"] && !pointed.text.isEmpty)
        let guess = CompactProvider.turn(from: ModelTurn(text: "click 1 2", calls: [], stop: .finished), isQueued: false, hasPicture: false)
        #expect(guess.calls.map(\.name) == ["screenshot"])
        // Sentences are not commands.
        #expect(turn("Type your name in the box").calls.isEmpty)
        #expect(turn("Here is how:\nclick 1 2").calls.map(\.name) == ["mixed text and commands"])
        #expect(turn("say Could not find it.", queued: true).calls.map(\.name) == ["finish_task"])
    }
}

@Suite struct GeminiTests {
    @Test func returnsTheSignatureWithTheCall() async throws {
        let t = FakeTransport(lines: [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","extra_content":{"google":{"thought_signature":"abc"}},"function":{"name":"screenshot","arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#, "data: [DONE]",
        ])
        let p = OpenAICompatibleProvider.gemini(key: { "k" }, transport: t)
        #expect(!p.isLocal && p.destination == "generativelanguage.googleapis.com" && p.dataWarning != nil)
        guard case .completed(let turn)? = try await collect(p.stream(hello)).last else { Issue.record("no turn"); return }
        #expect(turn.stop == .toolUse)
        #expect(turn.replay["tool_calls"]?.arrayValue?.first?["extra_content"]?["google"]?["thought_signature"] == "abc")
        #expect(t.requests[0].url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
    }

    @Test func asksForGridPositionsInsteadOfPixels() throws {
        let request = ModelRequest(instructions: ToolCatalog.instructions, messages: [])
        let body = try #require(String(data: OpenAICompatibleProvider.gemini(key: { nil }).body(for: request).data(), encoding: .utf8))
        #expect(body.contains("0 to 1000 grid") && !body.contains("pixels of"))
    }

    @Test func gridPositionsBecomePixels() {
        func pixels(_ v: JSONValue) -> JSONValue { PositionGrid.pixels(v, grid: 1000, width: 1200, height: 800) }
        #expect(pixels(["coordinate": [500, 250], "text": "cmd"]) == ["coordinate": [600, 200], "text": "cmd"])
        #expect(pixels(["region": [0, 0, 1000, 1000]]) == ["region": [0, 0, 1199, 799]])
        #expect(pixels(["points": [[100, 100], [200, 500]]]) == ["points": [[120, 80], [240, 400]]])
        #expect(pixels(["coordinate": [1500, 0]]) == ["coordinate": [1800, 0]])
    }

    @Test func rejectedKeysAreRecognised() {
        let body = #"[{"error":{"code":400,"message":"Please pass a valid API key","status":"INVALID_ARGUMENT"}}]"#
        #expect(ProviderHTTP.failure(status: 400, retryAfter: nil, body: body) == .unauthorized)
        #expect(ProviderHTTP.failure(status: 400, retryAfter: nil, body: #"[{"error":{"message":"Bad tool"}}]"#) == .rejected("Bad tool"))
    }
}

@Suite struct ParsingTests {
    @Test func keyChords() {
        #expect(KeyChord.parse("cmd+shift+s") == KeyChord(.character("s"), [.command, .shift]))
        #expect(KeyChord.parse("Return") == KeyChord(.named(.return)))
        #expect(KeyChord.parse("cmd++") == KeyChord(.character("+"), .command))
        #expect(KeyChord.parse("A") == KeyChord(.character("a"), .shift))
        #expect(KeyChord.parse("Page_Down") == KeyChord(.named(.pageDown)))
        #expect(KeyChord.parse("hyper+x") == nil && KeyChord.parse("") == nil)
    }

    @Test(arguments: [
        ("left_click", #"{"coordinate":[1]}"#), ("left_click", #"{"coordinate":[1,2],"text":"rm"}"#), ("zoom", #"{"region":[5,5,1,1]}"#),
        ("draw_stroke", #"{"points":[[1,1]]}"#), ("type", "{}"), ("scroll", #"{"scroll_direction":"sideways"}"#), ("format_disk", "{}"),
    ])
    func malformedCallsAreRejected(name: String, json: String) throws {
        let input = try JSONValue.parse(json)
        #expect(throws: ActionParseError.self) { try ActionParser.parse(name: name, input: input) }
    }

    @Test func amountsAreBounded() throws {
        #expect(try ActionParser.parse(name: "wait", input: ["duration": 9999]) == .wait(10))
        #expect(try ActionParser.parse(name: "scroll", input: ["scroll_direction": "down", "scroll_amount": 9999]) == .scroll(.down, amount: 50, at: nil, []))
    }

    @Test func imagesFitTheLimits() {
        #expect(ImageSizer.fit(PixelSize(width: 1920, height: 1080)) == PixelSize(width: 1456, height: 819))
        #expect(ImageSizer.fit(PixelSize(width: 1075, height: 1520)) == PixelSize(width: 924, height: 1306))
        #expect(ImageSizer.fit(PixelSize(width: 800, height: 600)) == PixelSize(width: 800, height: 600))
    }
}

@Suite struct LocalModelGuardTests {
    private func outcome(local: Bool, gigabytes: UInt64, allowed: Bool) async -> (sent: Int, error: ProviderError?) {
        let model = ScriptedModel([.say("hi")], isLocal: local)
        let guarded = LocalModelGuard(model, memory: gigabytes * 1_073_741_824, allowed: allowed)
        do {
            for try await _ in guarded.stream(ModelRequest(instructions: "", messages: [])) {}
            return (model.requests.count, nil)
        } catch { return (model.requests.count, error as? ProviderError) }
    }

    @Test func smallMacsNeverLoadALocalModelUnasked() async {
        let blocked = await outcome(local: true, gigabytes: 8, allowed: false)
        #expect(blocked.sent == 0)
        #expect(blocked.error?.needsSettings == true)
        #expect(await outcome(local: true, gigabytes: 8, allowed: true).sent == 1)
        #expect(await outcome(local: true, gigabytes: 16, allowed: false).sent == 1)
        #expect(await outcome(local: false, gigabytes: 8, allowed: false).sent == 1)
    }
}

@MainActor @Suite struct TaskStoreTests {
    private func file() -> URL { FileManager.default.temporaryDirectory.appending(path: "sidelight-\(UUID().uuidString)/store.json") }

    @Test func survivesARestartWithoutResumingWork() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = TaskStore(file: url)
        let id = try #require(store.addTask("  Tidy up ")).id
        store.addTask("Later")
        store.setStatus(id, .running)
        store.addNote("Likes tea", byAssistant: false)
        let again = TaskStore(file: url)
        #expect(again.tasks.map(\.title) == ["Tidy up", "Later"])
        #expect(again.tasks[0].status == .needsAttention)
        #expect(again.notes.map(\.text) == ["Likes tea"])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func keepsAFileItCannotRead() throws {
        let url = file()
        let folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = TaskStore(file: url)
        store.addTask("New")
        #expect(store.tasks.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }
}
