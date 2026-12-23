import Foundation
import Observation

/// Owns the microphone: live transcript, end-of-speech detection, spoken commands and talking over the assistant.
@MainActor @Observable public final class VoiceController {
    public private(set) var isListening = false
    public private(set) var heard = ""
    public private(set) var level = 0.0
    public private(set) var problem: String?
    /// Keep the microphone open between requests. Off means one utterance per press.
    public var handsFree = false

    /// Silence that ends an utterance.
    public var endOfSpeech = 1.1

    @ObservationIgnored public var input: any SpeechInput
    @ObservationIgnored private let engine: SessionEngine
    @ObservationIgnored private let spokenText: () -> String
    @ObservationIgnored private let clock: any SessionClock
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var session = 0
    /// Leading words of the current recording that were the assistant's own voice.
    @ObservationIgnored private var echoWords = 0

    /// `spokenText` returns what the assistant has said aloud in the last few seconds.
    public init(input: any SpeechInput, engine: SessionEngine, clock: any SessionClock = SystemClock(), spokenText: @escaping () -> String) {
        self.input = input; self.engine = engine; self.clock = clock; self.spokenText = spokenText
    }

    public func toggle() { isListening ? finishUtterance(keepOpen: false) : start() }

    public func start() {
        guard !isListening else { return }
        engine.stopSpeaking()
        problem = nil
        open()
    }

    /// Closes the microphone and forgets what was heard.
    public func cancel() {
        session += 1
        silenceTask?.cancel()
        listenTask?.cancel()
        input.stop()
        isListening = false
        heard = ""
        level = 0
    }

    public func clearProblem() { problem = nil }

    private func open() {
        session += 1
        let current = session
        isListening = true
        heard = ""
        echoWords = 0
        listenTask = Task { [weak self] in
            guard let self else { return }
            do {
                let events = try await self.input.start()
                guard current == self.session else { return }
                for try await event in events {
                    guard current == self.session else { return }
                    switch event {
                    case .level(let l): self.level = l
                    case .partial(let text): self.hear(text)
                    }
                }
                // The recogniser ended by itself, for example at its time limit.
                if current == self.session { self.finishUtterance(keepOpen: self.handsFree) }
            } catch {
                guard current == self.session else { return }
                self.cancel()
                self.problem = error.localizedDescription
            }
        }
    }

    private func hear(_ raw: String) {
        let spoken = spokenText()
        let words = raw.split(whereSeparator: \.isWhitespace)
        if !spoken.isEmpty {
            // The microphone also picks up the assistant, whose words come before those of a user talking over it.
            echoWords = max(echoWords, EchoFilter.leadingEcho(heard: raw, spoken: spoken))
        }
        let text = words.dropFirst(echoWords).joined(separator: " ")
        guard text != heard, !text.isEmpty else { return }
        let command = VoiceCommand.match(text)
        if !spoken.isEmpty {
            if command == nil, EchoFilter.isEcho(heard: text, spoken: spoken) { return }
            engine.stopSpeaking()
        }
        heard = text
        if let command, engine.phase.isTaskActive || engine.phase == .speaking {
            switch command {
            case .stop: engine.stop()
            case .pause: engine.pause()
            case .resume: engine.resume()
            }
            restart(keepOpen: handsFree || command == .pause)
            return
        }
        silenceTask?.cancel()
        silenceTask = Task { [weak self, clock, endOfSpeech] in
            try? await clock.sleep(endOfSpeech)
            guard !Task.isCancelled, let self else { return }
            self.finishUtterance(keepOpen: self.handsFree)
        }
    }

    private func finishUtterance(keepOpen: Bool) {
        let text = heard
        restart(keepOpen: keepOpen)
        guard !text.isEmpty else { return }
        // While a question is open, speech can turn it down or change the request, but never approve it: the microphone
        // may be hearing a video or another person. Approval takes a click or the shortcut.
        engine.submit(text)
    }

    private func restart(keepOpen: Bool) {
        cancel()
        if keepOpen { open() }
    }
}
