import AVFoundation
import SidelightCore
@preconcurrency import Speech

/// Live dictation through Apple's speech recogniser.
@MainActor public final class AppleSpeechInput: SpeechInput {
    private let onDeviceOnly: Bool
    private let locale: Locale
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var continuation: AsyncThrowingStream<SpeechEvent, any Error>.Continuation?

    /// With `onDeviceOnly`, audio never leaves the Mac. Otherwise Apple's servers may process it.
    public init(onDeviceOnly: Bool, locale: Locale = .current) { self.onDeviceOnly = onDeviceOnly; self.locale = locale }

    public func start() async throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        stop()
        if Permission.microphone.status == .notAsked { await Permission.microphone.request() }
        guard Permission.microphone.status == .granted else { throw SpeechError.notPermitted("Microphone access is off. Turn it on in System Settings, or type instead.") }
        if Permission.speech.status == .notAsked { await Permission.speech.request() }
        guard Permission.speech.status == .granted else { throw SpeechError.notPermitted("Speech recognition is off. Turn it on in System Settings, or type instead.") }
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else {
            throw SpeechError.unavailable("Speech recognition is not available for your language right now. You can type instead.")
        }
        if onDeviceOnly, !recognizer.supportsOnDeviceRecognition {
            throw SpeechError.unavailable("On-device speech recognition is not installed for your language. Turn on Dictation in System Settings > Keyboard, or allow Apple's servers in Sidelight's Voice settings.")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDeviceOnly
        request.taskHint = .dictation
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.unavailable("No microphone was found.") }

        let (stream, continuation) = AsyncThrowingStream<SpeechEvent, any Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            request.append(buffer)
            continuation.yield(.level(Self.level(buffer)))
        }
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw SpeechError.unavailable("The microphone could not be started. \(error.localizedDescription)")
        }
        task = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result { continuation.yield(.partial(result.bestTranscription.formattedString)) }
            if let error = error as NSError? {
                // 1110 means that nothing was said, and 216, 301 and 203 that the request was ended. None is a fault.
                let quiet = error.domain == "kAFAssistantErrorDomain" && [1110, 216, 203].contains(error.code) || error.code == 301
                if quiet { continuation.finish() } else { continuation.finish(throwing: SpeechError.unavailable("Speech recognition stopped. \(error.localizedDescription)")) }
            } else if result?.isFinal == true { continuation.finish() }
        }
        self.engine = engine
        self.request = request
        self.continuation = continuation
        return stream
    }

    public func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        request?.endAudio()
        task?.cancel()
        continuation?.finish()
        engine = nil; request = nil; task = nil; continuation = nil
    }

    private nonisolated static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        return min(1, Double((sum / Float(buffer.frameLength)).squareRoot()) * 8)
    }
}

/// Used when voice input is switched off.
@MainActor public final class NoSpeechInput: SpeechInput {
    public init() {}
    public func start() async throws -> AsyncThrowingStream<SpeechEvent, any Error> {
        throw SpeechError.unavailable("Voice input is switched off in Settings.")
    }
    public func stop() {}
}

/// Speaks with the voices installed on the Mac.
@MainActor public final class AppleSpeechOutput: NSObject, SpeechOutput, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting = Set<ObjectIdentifier>()
    private var recent: [(text: String, until: Date)] = []
    public var isMuted = false { didSet { if isMuted { stop() } } }
    public var voiceID: String?
    public var rate: Float = AVSpeechUtteranceDefaultSpeechRate

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public var isSpeaking: Bool { !waiting.isEmpty }

    /// Words said aloud now or in the last two seconds, which the microphone may still be hearing.
    public var audibleText: String {
        recent.removeAll { $0.until < Date() }
        return recent.map(\.text).joined(separator: " ")
    }

    public func enqueue(_ sentence: String) {
        guard !isMuted else { return }
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.voice = voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? AVSpeechSynthesisVoice(language: nil)
        utterance.rate = rate
        waiting.insert(ObjectIdentifier(utterance))
        recent.append((sentence, .distantFuture))
        synthesizer.speak(utterance)
    }

    public func stop() {
        waiting.removeAll()
        settle()
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func settle() { recent = recent.map { ($0.text, min($0.until, Date().addingTimeInterval(2))) } }

    private func done(_ id: ObjectIdentifier) {
        waiting.remove(id)
        if waiting.isEmpty { settle() }
    }

    public nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in self.done(id) }
    }
    public nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in self.done(id) }
    }
}
