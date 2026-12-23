import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

@MainActor @Suite struct VoiceTests {
    @MainActor final class Rig {
        let h: Harness
        let mic = FakeSpeechInput()
        let voice: VoiceController
        var spoken = ""
        init(_ steps: [ScriptedModel.Step], handsFree: Bool = false) {
            h = Harness(steps)
            var read: () -> String = { "" }
            voice = VoiceController(input: mic, engine: h.engine) { read() }
            read = { [unowned self] in self.spoken }
            voice.handsFree = handsFree
            voice.endOfSpeech = 0.05
        }
        func open() async { voice.start(); await h.until("the microphone") { mic.isOpen } }
    }

    @Test func silenceEndsTheUtterance() async {
        let r = Rig([.say("Hi.")])
        await r.open()
        r.mic.hear("open")
        r.mic.hear("open the calendar")
        await r.h.until("a request") { r.h.model.requests.count == 1 }
        #expect(r.h.engine.transcript.first?.text == "open the calendar")
        #expect(!r.voice.isListening && !r.mic.isOpen, "the microphone closes after one utterance")
    }

    @Test func handsFreeKeepsListeningAndObeysStop() async {
        let r = Rig([.hang("")], handsFree: true)
        await r.open()
        r.mic.hear("do something long")
        await r.h.until("a request") { r.h.model.requests.count == 1 }
        await r.h.until("the microphone again") { r.mic.starts == 2 && r.mic.isOpen }
        r.mic.hear("stop")
        await r.h.until("stop") { r.h.engine.phase == .idle }
        #expect(r.h.engine.transcript.count == 1, "a command is not sent to the model")
        r.voice.cancel()
    }

    @Test func pauseAndResumeByVoice() async {
        let r = Rig([.hang(""), .say("Done.")], handsFree: true)
        r.h.engine.submit("Go")
        await r.h.until("a request") { r.h.model.requests.count == 1 }
        await r.open()
        r.mic.hear("Pause, please.")
        await r.h.until("pause") { r.h.engine.phase == .paused(.userRequested) }
        await r.h.until("the microphone again") { r.mic.starts == 2 && r.mic.isOpen }
        r.mic.hear("continue")
        await r.h.until("the answer") { r.h.speech.spoken == ["Done."] }
        r.voice.cancel()
    }

    @Test func theAssistantDoesNotAnswerItself() async {
        let r = Rig([.hang("")], handsFree: true)
        r.h.engine.submit("Go")
        await r.h.until("a request") { r.h.model.requests.count == 1 }
        r.spoken = "I am opening the settings window now."
        await r.open()
        r.mic.hear("opening the settings window")
        try? await Task.sleep(for: .milliseconds(120))
        #expect(r.h.engine.transcript.count == 1)
        r.mic.hear("opening the settings window stop")
        await r.h.until("stop") { r.h.engine.phase == .idle }
        r.voice.cancel()
    }

    @Test func speechCannotApprove() async {
        let r = Rig([.act([.look, .click(1, 1)]), .say("ok")])
        r.h.engine.submit("Click")
        await r.h.until("a question") { r.h.engine.pendingApproval != nil }
        await r.open()
        r.mic.hear("yes approve")
        await r.h.idle()
        #expect(r.h.poster.events.isEmpty)
    }

    @Test func microphoneProblemsAreShown() async {
        let r = Rig([])
        r.mic.error = .notPermitted("Microphone access is off.")
        r.voice.start()
        await r.h.until("the problem") { r.voice.problem == "Microphone access is off." }
        #expect(!r.voice.isListening)
    }
}

@Suite struct SpeechTextTests {
    @Test func sentencesAreSplitAsTheyArrive() {
        var c = SentenceChunker()
        #expect(c.push("Version 3.5 is o").isEmpty)
        #expect(c.push("ut. Next one! And") == ["Version 3.5 is out.", "Next one!"])
        #expect(c.push(" e.g. this\nthen") == ["And e.g. this"])
        #expect(c.finish() == "then")
        #expect(c.finish() == nil)
    }

    @Test(arguments: [("Stop!", VoiceCommand.stop), ("stop stop", .stop), ("okay, pause", .pause), ("Hold on.", .pause), ("keep going", .resume)])
    func commands(text: String, command: VoiceCommand) { #expect(VoiceCommand.match(text) == command) }

    @Test(arguments: ["stop the timer at five", "continue the story about bees", "", "pause the music"])
    func requestsAreNotCommands(text: String) { #expect(VoiceCommand.match(text) == nil) }
}
