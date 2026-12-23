import AppKit
import SidelightCore
import SidelightMac
import SwiftUI

/// Connects the core to the Mac. Owns everything that lives as long as the app does.
@MainActor @Observable final class AppModel {
    var preferences: Preferences
    let store: TaskStore
    private(set) var engine: SessionEngine
    private(set) var voice: VoiceController
    /// Rechecked while a window that shows it is open.
    private(set) var permissions: [Permission: Permission.Status] = [:]
    private(set) var keyStored = false
    var takenShortcuts: [HotKeys.Action] = []
    /// Set when Settings should open on the model page.
    var openSettings: () -> Void = {}
    var openPractice: () -> Void = {}

    let desk = PracticeDesk()
    @ObservationIgnored let panel = PanelController()
    @ObservationIgnored private let gate = ControlGate()
    @ObservationIgnored private let capturer = MacScreenCapturer()
    @ObservationIgnored private let inspector = MacInspector()
    @ObservationIgnored private let overlay = AnnotationOverlay()
    @ObservationIgnored let speaker = AppleSpeechOutput()
    @ObservationIgnored private let poster: MacEventPoster
    @ObservationIgnored private let monitor: UserInputMonitor
    @ObservationIgnored private var isDemo: Bool
    private(set) var afterDemo: ProviderKind?

    init(preferences: Preferences, store: TaskStore) {
        self.preferences = preferences
        self.store = store
        let relay = Relay()
        let monitor = UserInputMonitor(gate: gate) { Task { @MainActor in relay.stop() } }
        self.monitor = monitor
        poster = MacEventPoster { monitor.isActive }
        isDemo = preferences.provider == .demo
        panel.overlay = overlay
        let demo = isDemo
        let engine = SessionEngine(
            model: Self.model(preferences, desk),
            dependencies: Self.dependencies(demo: demo, desk: desk, capturer: capturer, poster: poster, inspector: inspector,
                                            speaker: speaker, overlay: overlay, panel: panel, store: store, gate: gate),
            settings: preferences.engineSettings)
        self.engine = engine
        let speaker = speaker
        voice = VoiceController(input: Self.speechInput(preferences), engine: engine) { speaker.audibleText }
        relay.stop = { [weak self] in self?.stop() }
        applySettings()
        refresh()
    }

    /// Lets the input monitor, created first, reach the model.
    private final class Relay: @unchecked Sendable { @MainActor var stop: () -> Void = {}; nonisolated init() {} }

    // MARK: Actions

    func send(_ text: String) {
        leaveDemo()
        begin(text)
    }

    private func begin(_ text: String) {
        monitor.startIfPossible()
        if isDemo { openPractice() }
        engine.submit(text)
    }

    /// Stops the task, the voice and the microphone.
    func stop() {
        engine.stop()
        voice.cancel()
    }

    func togglePause() { if case .paused = engine.phase { engine.resume() } else if engine.phase.isTaskActive { engine.pause() } }

    func toggleVoice() {
        leaveDemo()
        monitor.startIfPossible()
        voice.toggle()
    }

    func runDemo() {
        if preferences.provider != .demo {
            afterDemo = preferences.provider
            preferences.provider = .demo
            afterDemo.map(preferences.keepForNextLaunch)
            applyProvider()
        }
        begin("Show me what you can do")
    }

    /// Goes back to the user's own model with their first request after a demo that they started from another one.
    private func leaveDemo() {
        guard let provider = afterDemo, !engine.phase.isTaskActive else { return }
        afterDemo = nil
        guard preferences.provider == .demo else { return }
        preferences.provider = provider
        applyProvider()
    }

    func runNextTask() {
        leaveDemo()
        monitor.startIfPossible()
        engine.startNextQueuedTask()
    }

    /// The user's own use of the practice window counts as taking over, as it would in any other app.
    func noteDemoInput(_ kind: UserInputKind) { if isDemo { gate.noteUserInput(kind) } }

    // MARK: Settings

    func applySettings() {
        engine.settings = preferences.engineSettings
        capturer.exclude(Set(preferences.excludedApps))
        speaker.isMuted = preferences.muted
        speaker.voiceID = preferences.voiceID.isEmpty ? nil : preferences.voiceID
        voice.handsFree = preferences.handsFree
    }

    func applyVoiceInput() {
        voice.cancel()
        voice.input = Self.speechInput(preferences)
    }

    /// Ends the current conversation, because it must not carry over to another company's model.
    func applyProvider() {
        let demo = preferences.provider == .demo
        if demo == isDemo {
            engine.use(Self.model(preferences, desk))
        } else {
            stop()
            engine.newConversation()
            isDemo = demo
            engine = SessionEngine(
                model: Self.model(preferences, desk),
                dependencies: Self.dependencies(demo: demo, desk: desk, capturer: capturer, poster: poster, inspector: inspector,
                                                speaker: speaker, overlay: overlay, panel: panel, store: store, gate: gate),
                settings: preferences.engineSettings)
            let speaker = speaker
            voice = VoiceController(input: Self.speechInput(preferences), engine: engine) { speaker.audibleText }
            applySettings()
        }
        refresh()
    }

    func storeKey(_ key: String?) -> String? {
        guard let host = preferences.keyHost else { return nil }
        defer { refresh() }
        return Keychain.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: host)
    }

    func refresh() {
        permissions = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.status) })
        keyStored = preferences.keyHost.map(Keychain.hasKey) ?? false
        monitor.startIfPossible()
    }

    func updateOwnInterface(frames: [CGRect], hasFocus: Bool) {
        monitor.setOwnInterface(frames: frames, hasFocus: hasFocus)
        inspector.setOwnInterface(frames: frames)
    }

    /// What still stands between the user and a working setup, in the order to fix it.
    var missing: String? {
        guard ![.free, .demo].contains(preferences.provider) else { return nil }
        if preferences.provider == .cloudflare, CompactProvider.accountID(in: preferences.cloudflareAccount) == nil { return "Enter your Cloudflare account ID." }
        if [.cloudflare, .gemini, .anthropic].contains(preferences.provider), !keyStored { return "Add an API key to connect the model." }
        if preferences.provider == .compatible, preferences.serverURL.isEmpty || preferences.serverModel.isEmpty { return "Enter your server's address and model." }
        return nil
    }

    // MARK: Building

    private static func model(_ p: Preferences, _ desk: PracticeDesk) -> any ModelProvider {
        let host = p.keyHost
        let key: @Sendable () -> String? = { host.flatMap(Keychain.key(for:)) }
        switch p.provider {
        case .demo: return DemoModel(desk: desk)
        case .free: return CompactProvider.ovhCloud()
        case .cloudflare: return CompactProvider.cloudflare(account: p.cloudflareAccount, key: key)
        case .gemini: return OpenAICompatibleProvider.gemini(key: key)
        case .anthropic: return AnthropicProvider(settings: .init(model: p.anthropicModel, effort: p.effort), key: key)
        case .compatible: return LocalModelGuard(OpenAICompatibleProvider(model: p.serverModel, baseURL: p.serverURL, key: key), allowed: p.allowHeavyLocalModel)
        }
    }

    private static func speechInput(_ p: Preferences) -> any SpeechInput {
        p.voiceInput == .off ? NoSpeechInput() : AppleSpeechInput(onDeviceOnly: p.voiceInput == .onDevice)
    }

    private static func dependencies(demo: Bool, desk: PracticeDesk, capturer: MacScreenCapturer, poster: MacEventPoster, inspector: MacInspector,
                                     speaker: AppleSpeechOutput, overlay: AnnotationOverlay, panel: PanelController,
                                     store: TaskStore, gate: ControlGate) -> EngineDependencies {
        EngineDependencies(
            capturer: demo ? DemoCapturer(desk: desk) : capturer,
            poster: demo ? DemoPoster(desk: desk) : poster,
            inspector: demo ? DemoInspector(desk: desk) : inspector,
            apps: demo ? NoApps() : MacAppOpener(),
            speech: speaker, board: AnnotationBoard(surface: overlay), presence: panel, store: store, gate: gate)
    }
}
