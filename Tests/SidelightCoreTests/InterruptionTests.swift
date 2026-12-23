import CoreGraphics
import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

/// The promises that matter most: the user can always stop, pause, redirect or simply grab the mouse.
@MainActor @Suite struct InterruptionTests {
    private let long = String(repeating: "abcdefghij", count: 200)

    /// Starts typing a long text and returns once some of it has been sent.
    private func typing(_ next: [ScriptedModel.Step] = [.say("ok")]) async -> Harness {
        let h = Harness([.act([.look, .type(long), .type("after")])] + next)
        h.engine.submit("Type")
        _ = await h.answer(.forTask)
        await h.until("typing") { h.poster.typed.count > 20 }
        return h
    }

    @Test func stopEndsInputBeforeItReturns() async {
        let h = await typing()
        h.engine.stop()
        let sent = h.poster.events.count
        #expect(h.engine.phase == .idle)
        try? await Task.sleep(for: .milliseconds(80))
        // Releasing a key or button that was down is the only thing allowed after a stop.
        #expect(h.poster.events.dropFirst(sent).allSatisfy { if case .key(_, false) = $0 { true } else { false } })
        #expect(h.poster.typed.count < long.count)
        #expect(h.model.requests.count == 1, "nothing more is sent to the model")
        #expect(h.engine.phase == .idle)
    }

    @Test func stopCancelsTheReplyAndSilencesSpeech() async {
        let h = Harness([.hang("One sentence. And ")])
        h.speech.staysSpeaking = true
        h.engine.submit("Talk")
        await h.until("speech") { h.speech.spoken == ["One sentence."] }
        h.engine.stop()
        #expect(!h.speech.isSpeaking)
        #expect(h.engine.phase == .idle)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(h.speech.spoken == ["One sentence."])
    }

    @Test func takingTheMousePausesMidActionAndResumeLooksAgain() async {
        let h = await typing([.act([.type("blind")]), .act([.look, .type("Z")]), .say("ok")])
        h.gate.noteUserInput(.pointer(distance: 40))
        let sent = h.poster.typed.count
        await h.until("pause") { h.engine.phase == .paused(.userTookOver) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(h.poster.typed.count == sent)
        #expect(h.model.requests.count == 1, "nothing is sent while the user is in control")

        h.engine.resume()
        await h.idle()
        let first = h.results(inRequest: 1)
        #expect(first[1].text.contains("characters had been typed"))
        #expect(first[2].text == "Not executed: the user interrupted.")
        #expect(h.results(inRequest: 2).first?.isError == true, "acting on the old picture is refused")
        #expect(h.poster.typed.hasSuffix("Z") && !h.poster.typed.contains("blind"))
    }

    @Test func smallBumpsDoNotTakeOver() async {
        let h = await typing()
        h.gate.noteUserInput(.pointer(distance: 3))
        #expect(h.gate.current == .running)
        h.engine.stop()
    }

    @Test func pauseWhileThinkingCancelsTheRequestAndResumeRepeatsIt() async {
        let h = Harness([.hang(""), .say("Answer.")])
        h.engine.submit("Think")
        await h.until("a request") { h.model.requests.count == 1 }
        h.engine.pause()
        #expect(h.engine.phase == .paused(.userRequested))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(h.model.requests.count == 1)
        h.engine.resume()
        await h.until("the answer") { h.speech.spoken == ["Answer."] }
        await h.idle()
    }

    @Test func newWordsRedirectARunningTask() async {
        let h = Harness([.hang(""), .say("Blue it is.")])
        h.engine.submit("Make it red")
        await h.until("a request") { h.model.requests.count == 1 }
        h.engine.submit("Actually, blue")
        await h.idle()
        #expect(h.model.requests.count == 2)
        #expect(h.model.requests[1].messages.last == .user([.text(ToolCatalog.additionPrefix + "Actually, blue")]))
    }

    @Test func newWordsDuringAnActionSkipTheRest() async {
        let h = await typing()
        h.engine.submit("Wait, use the other field")
        await h.idle()
        #expect(h.results(inRequest: 1).last?.text.contains("said something new") == true)
        #expect(!h.poster.typed.hasSuffix("after"))
        #expect(h.model.requests[1].messages.last == .user([.text(ToolCatalog.additionPrefix + "Wait, use the other field")]))
    }

    @Test func stopThenNewRequestKeepsHistoryInOrder() async {
        let h = await typing([.say("Fresh.")])
        h.engine.stop()
        h.engine.submit("Something else")
        await h.until("the answer") { h.speech.spoken.contains("Fresh.") }
        let messages = h.model.requests.last!.messages
        guard messages.count == 4, case .assistant(let turn) = messages[1], case .toolResults(let results) = messages[2],
              case .user = messages[3] else {
            Issue.record("Unexpected history: \(messages.count) messages")
            return
        }
        #expect(turn.calls.map(\.id) == results.map(\.call.id), "every call is answered")
    }

    @Test func stopWhileAQuestionIsOpen() async {
        let h = Harness([.act([.look, .click(10, 10)])])
        h.engine.submit("Click")
        await h.until("a question") { h.engine.pendingApproval != nil }
        h.engine.stop()
        #expect(h.engine.pendingApproval == nil)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(h.poster.events.isEmpty)
        #expect(h.engine.phase == .idle)
    }

    @Test func aDragReleasesTheButtonWhenInterrupted() async {
        let h = Harness([.act([.look, .make("left_click_drag", ["start_coordinate": [10, 10], "coordinate": [200, 200]])]), .say("ok")])
        let gate = h.gate
        h.poster.onPost { event, _ in
            // Off the lock, as a real event tap would be.
            if case .drag = event { DispatchQueue.global().async { gate.noteUserInput(.click) } }
        }
        h.engine.submit("Drag")
        _ = await h.answer(.once)
        await h.until("pause") { h.engine.phase == .paused(.userTookOver) || h.engine.phase == .idle }
        #expect(h.buttonBalance == 0)
        h.engine.stop()
    }

    @Test func aBusyUserIsWaitedForThenLeftAlone() async {
        let h = Harness([.act([.look, .click(10, 10)]), .say("ok")])
        let gate = h.gate
        let busy = Task.detached { while !Task.isCancelled { gate.noteUserInput(.pointer(distance: 50)); await Task.yield() } }
        h.engine.submit("Click")
        await h.until("pause") { h.engine.phase == .paused(.userTookOver) }
        busy.cancel()
        #expect(h.poster.events.isEmpty)
        h.engine.stop()
    }

    @Test func userInputMakesThePictureOutOfDate() async {
        let h = Harness([.act([.look]), .act([.click(10, 10)]), .say("ok")])
        let gate = h.gate
        h.engine.submit("Click")
        await h.until("a picture") { h.capturer.captures.count == 1 }
        gate.noteUserInput(.click)
        gate.resume()
        await h.until("the end", seconds: 8) { h.engine.phase == .idle || h.engine.pendingApproval != nil || h.engine.phase == .paused(.userTookOver) }
        #expect(h.poster.events.isEmpty)
        h.engine.stop()
    }
}

@Suite struct ControlGateTests {
    @Test func nothingPassesOnceStopReturns() async {
        for _ in 0..<200 {
            let gate = ControlGate()
            let permit = gate.begin()
            let poster = RecordingPoster()
            let worker = Task.detached { while (try? gate.perform(permit) { try poster.post(.text("x")) }) != nil {} }
            gate.stop()
            let count = poster.events.count
            await worker.value
            #expect(poster.events.count == count)
        }
    }

    @Test func oldPermitsStayInvalid() {
        let gate = ControlGate()
        let old = gate.begin()
        gate.stop()
        _ = gate.begin()
        #expect(throws: GateError.stopped) { try gate.requireRunning(old) }
    }

    @Test func waitersResumeOrFail() async throws {
        let gate = ControlGate()
        let permit = gate.begin()
        gate.pause(.userRequested)
        let resumed = Task { try await gate.waitUntilRunning(permit) }
        try await Task.sleep(for: .milliseconds(10))
        gate.resume()
        try await resumed.value

        gate.pause(.userRequested)
        let cancelled = Task { try await gate.waitUntilRunning(permit) }
        try await Task.sleep(for: .milliseconds(10))
        cancelled.cancel()
        await #expect(throws: GateError.stopped) { try await cancelled.value }
    }

    @Test func slowDriftIsNotATakeover() {
        final class Clock: @unchecked Sendable { var time = 0.0 }  // used from this thread only
        let clock = Clock()
        let gate = ControlGate(now: { clock.time })
        _ = gate.begin()
        gate.enterControl()
        for _ in 0..<20 { clock.time += 0.4; gate.noteUserInput(.pointer(distance: 5)) }
        #expect(gate.current == .running)
        for _ in 0..<4 { clock.time += 0.01; gate.noteUserInput(.pointer(distance: 5)) }
        #expect(gate.current == .paused(.userTookOver))
    }
}
