import CoreGraphics
import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

@MainActor @Suite struct EngineTests {
    @Test func answersInSpeechAndText() async {
        let h = Harness([.say("It is sunny. Take a hat.")])
        h.engine.submit("What is the weather?")
        await h.until("both sentences") { h.speech.spoken.count == 2 }
        await h.idle()
        #expect(h.speech.spoken == ["It is sunny.", "Take a hat."])
        #expect(h.engine.transcript.map(\.role) == [.user, .assistant])
        #expect(h.capturer.captures.isEmpty, "nothing is captured unless the model asks")
    }

    @Test func looksThenClicksAtTheRightPlace() async {
        let h = Harness([.act([.look]), .act([.click(250, 150)]), .say("Clicked.")])
        h.engine.submit("Make a new note")
        #expect(await h.answer(.forTask)?.title == "Use Notes?")
        await h.idle()
        // The picture is 500 by 300 for a 1000 by 600 display, so image (250, 150) is point (500, 300).
        #expect(h.poster.events.contains(.button(.left, down: true, at: CGPoint(x: 500, y: 300), clickCount: 1, [])))
        #expect(h.buttonBalance == 0)
        #expect(h.results(inRequest: 2).last?.images.count == 1, "the outcome is shown without another round trip")
        #expect(h.presence.madeWay > 0)
        #expect(h.presence.pointer == nil)
    }

    @Test func waitsForItsTurnWithoutFailing() async {
        let limit = ScriptedModel.Step.fail(.rateLimited(retryAfter: 30))
        let h = Harness([limit, limit, limit, limit, .say("Here.")])
        h.engine.submit("Hello")
        await h.idle()
        #expect(h.engine.transcript.last?.text.contains("Here.") == true)
    }

    @Test func doesNotWaitForHours() async {
        let h = Harness([.fail(.rateLimited(retryAfter: 700_000)), .say("Too late.")])
        h.engine.submit("Hello")
        await h.until("a failure") { if case .failed = h.engine.phase { true } else { false } }
        #expect(h.model.requests.count == 1)
    }

    @Test func gridModelsClickAtTheRightPlaceAndWarnFirst() async {
        let h = Harness([.act([.look]), .act([.click(500, 250)]), .say("Clicked.")], settings: EngineSettings(screenAccess: .askEachTask),
                        local: false, positionGrid: 1000, dataWarning: "People may see them.")
        h.engine.submit("Make a new note")
        #expect(await h.answer(.forTask)?.detail.contains("People may see them.") == true)
        _ = await h.answer(.once)
        await h.idle()
        // Halfway across and a quarter down the 1000 by 600 display.
        #expect(h.poster.events.contains(.button(.left, down: true, at: CGPoint(x: 500, y: 150), clickCount: 1, [])))
        #expect(h.results(inRequest: 1).first?.text.contains("pixels") == false)
    }

    @Test func pointsOnASecondDisplayUseItsOrigin() async {
        let h = Harness([.act([.make("switch_display", ["display_id": 2])]), .act([.look]), .act([.click(100, 50)]), .say("ok")])
        h.engine.submit("Click on the left screen")
        _ = await h.answer(.once)
        await h.idle()
        #expect(h.poster.events.contains(.button(.left, down: true, at: CGPoint(x: -600, y: 0), clickCount: 1, [])))
        #expect(h.capturer.captures.first?.0 == 2)
    }

    @Test func refusesToActWithoutLooking() async {
        let h = Harness([.act([.click(5, 5)]), .say("ok")])
        h.engine.submit("Click")
        await h.idle()
        #expect(h.poster.events.isEmpty)
        #expect(h.results(inRequest: 1).first?.isError == true)
    }

    @Test func pointsOutsideThePictureAreRejectedNotClamped() async {
        let h = Harness([.act([.look, .click(900, 10)]), .say("ok")])
        h.engine.submit("Click")
        await h.idle()
        #expect(h.poster.events.isEmpty)
        #expect(h.results(inRequest: 1).last?.text.contains("outside") == true)
    }

    @Test func aFailureSkipsTheRestOfTheBatchAndAnswersEveryCall() async {
        let h = Harness([.act([.look, .make("key", ["text": "nonsense"]), .type("abc")]), .say("ok")])
        h.engine.submit("Go")
        await h.idle()
        let results = h.results(inRequest: 1)
        #expect(results.map(\.isError) == [false, true, true])
        #expect(results[2].text == "Not executed: an earlier computer action in this turn failed.")
        #expect(h.poster.typed.isEmpty)
    }

    @Test func drawsAndErases() async {
        let h = Harness([
            .act([.look, .make("draw_label", ["coordinate": [100, 50], "text": "Here"]),
                  .make("draw_stroke", ["points": [[10, 10], [20, 20], [30, 10]], "color": "red"]),
                  .make("draw_box", ["region": [10, 10, 60, 60]])]),
            .act([.make("erase", ["ids": ["d1"]])]), .say("See the stroke."),
        ])
        h.engine.submit("Show me")
        await h.idle()
        #expect(h.surface.shown.map(\.id) == ["d2", "d3"])
        #expect(h.surface.shown.first?.shape == .stroke([CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 20)]))
        h.engine.clearDrawings()
        #expect(h.surface.shown.isEmpty)
        #expect(h.poster.events.isEmpty)
    }

    @Test func retriesTransientFailuresThenReportsThem() async {
        let h = Harness([.fail(.unavailable("x")), .say("Back.")])
        h.engine.submit("Hi")
        await h.until("an answer") { h.speech.spoken == ["Back."] }

        let broken = Harness([.fail(.unavailable("x")), .fail(.unavailable("x")), .fail(.unavailable("x")), .say("Recovered.")])
        broken.engine.submit("Hi")
        await broken.until("failure") { if case .failed = broken.engine.phase { true } else { false } }
        guard case .failed(let failure) = broken.engine.phase else { return }
        #expect(failure.canRetry && !failure.needsSettings)
        broken.engine.retry()
        await broken.until("recovery") { broken.speech.spoken == ["Recovered."] }
        #expect(broken.model.requests.last?.messages.count == 1, "retrying does not repeat the user's message")
    }

    @Test func aMissingKeyPointsToSettings() async {
        let h = Harness([.fail(.missingKey)])
        h.engine.submit("Hi")
        await h.until("failure") { if case .failed = h.engine.phase { true } else { false } }
        guard case .failed(let failure) = h.engine.phase else { return }
        #expect(failure.needsSettings)
        #expect(h.model.requests.count == 1, "a missing key is not retried")
    }

    @Test func missingPermissionsReachTheModelAsErrors() async {
        let h = Harness([.act([.look]), .say("Please allow screen recording.")])
        h.capturer.error = .notPermitted
        h.engine.submit("Look")
        await h.idle()
        #expect(h.results(inRequest: 1).first?.text.contains("Screen Recording") == true)

        let noInput = Harness([.act([.look, .click(1, 1)]), .say("ok")])
        noInput.poster.isPermitted = false
        noInput.engine.submit("Click")
        _ = await noInput.answer(.once)
        await noInput.idle()
        #expect(noInput.results(inRequest: 1).last?.text.contains("Accessibility") == true)
        #expect(noInput.poster.events.isEmpty)
    }

    @Test func stopsAfterTheStepLimit() async {
        let h = Harness(Array(repeating: .act([.look]), count: 10), settings: EngineSettings(screenAccess: .always, maxSteps: 3))
        h.engine.submit("Loop")
        await h.idle()
        #expect(h.model.requests.count == 3)
        #expect(h.engine.transcript.last?.role == .event)
    }

    @Test func refusedRequestsAreNotSentAgain() async {
        let h = Harness([.turn(ModelTurn(text: "", calls: [], stop: .refused)), .say("Hello.")])
        h.engine.submit("first")
        await h.until("failure") { if case .failed = h.engine.phase { true } else { false } }
        h.engine.submit("second")
        await h.until("answer") { h.model.requests.count == 2 }
        #expect(!"\(h.model.requests[1].messages)".contains("first"))
    }

    // MARK: Queue and notes

    @Test func aChatCannotFinishAQueuedTask() async {
        let h = Harness([.act([.make("finish_task", ["outcome": "done", "summary": "Saved"])]), .say("a"), .say("No result.")])
        h.store.addTask("one")
        h.engine.submit("Hello")
        await h.idle()
        h.engine.startNextQueuedTask()
        await h.until("the task to end") { h.store.tasks[0].status == .needsAttention }
        #expect(h.store.tasks[0].result != "Saved")
    }

    @Test func queueRunsOneByOneAndRecordsResults() async {
        let finish: (String, String) -> ScriptedModel.Step = { .act([.make("finish_task", ["outcome": .string($0), "summary": .string($1)])]) }
        let h = Harness([finish("done", "First finished"), .say("a"), finish("blocked", "Needs a password"), .say("b"), .say("never")],
                        settings: EngineSettings(screenAccess: .always, runQueueAutomatically: true))
        ["one", "two", "three"].forEach { h.store.addTask($0) }
        h.engine.startNextQueuedTask()
        await h.until("second task to end") { h.store.tasks[1].status == .needsAttention }
        await h.idle()
        #expect(h.store.tasks.map(\.status) == [.done, .needsAttention, .waiting], "a blocked task holds the queue")
        #expect(h.store.tasks[0].result == "First finished")
    }

    @Test func theModelCanQueueButNotStartTasks() async {
        let h = Harness([.act([.make("queue_task", ["title": "Tidy desktop"]), .make("save_note", ["text": "Prefers metric"])]), .say("Added.")],
                        settings: EngineSettings(screenAccess: .always, runQueueAutomatically: true))
        h.engine.submit("Remind me later")
        await h.idle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(h.store.tasks.map(\.status) == [.waiting])
        #expect(h.store.notes.first?.byAssistant == true)
        h.engine.newConversation()
        h.engine.submit("Hello")
        await h.until("a request") { h.model.requests.count == 3 }
        #expect("\(h.model.requests[2].messages)".contains("Prefers metric"), "notes carry over to new conversations")
    }

    @Test func changingProviderDropsTheConversation() async {
        let h = Harness([.say("Hi.")])
        h.engine.submit("My secret plan")
        await h.idle()
        let other = ScriptedModel([.say("Hello.")])
        h.engine.use(other)
        h.engine.submit("New")
        await h.until("a request") { other.requests.count == 1 }
        #expect(!"\(other.requests[0].messages)".contains("secret"))
    }
}
