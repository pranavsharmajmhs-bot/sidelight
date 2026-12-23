import AppKit
import AVFoundation
import SidelightCore
import SidelightMac
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State var tab = Tab.model
    enum Tab: Hashable { case model, voice, control, privacy }

    var body: some View {
        TabView(selection: $tab) {
            Form { ModelSettings(model: model) }.formStyle(.grouped).tabItem { Label("Model", systemImage: "cpu") }.tag(Tab.model)
            Form { voice }.formStyle(.grouped).tabItem { Label("Voice", systemImage: "waveform") }.tag(Tab.voice)
            Form { control }.formStyle(.grouped).tabItem { Label("Control", systemImage: "hand.raised") }.tag(Tab.control)
            Form { privacy }.formStyle(.grouped).tabItem { Label("Privacy", systemImage: "eye.slash") }.tag(Tab.privacy)
        }
        .frame(width: 540, height: 500)
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var voice: some View {
        Section {
            Picker("Recognise speech", selection: $model.preferences.voiceInput) { ForEach(VoiceInput.allCases) { Text($0.title).tag($0) } }
                .onChange(of: model.preferences.voiceInput) { model.applyVoiceInput() }
            Toggle("Keep listening between requests", isOn: applied(\.handsFree))
        } footer: {
            Text(model.preferences.voiceInput == .appleServers ? "Apple may process recordings of your voice. The model provider only ever receives the text."
                 : "Your voice stays on this Mac. The model provider only ever receives the text.").font(.callout).foregroundStyle(.secondary)
        }
        Section {
            Toggle("Speak replies", isOn: Binding(get: { !model.preferences.muted }, set: { model.preferences.muted = !$0; model.applySettings() }))
            Toggle("Speak progress while working", isOn: applied(\.speakProgress))
            Picker("Voice", selection: applied(\.voiceID)) {
                Text("System default").tag("")
                ForEach(voices, id: \.identifier) { Text("\($0.name) (\($0.language))").tag($0.identifier) }
            }
            Button("Play a sample") { model.speaker.enqueue("I will ask before I send, buy or delete anything.") }
        }
    }

    private var voices: [AVSpeechSynthesisVoice] {
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }.sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    @ViewBuilder private var control: some View {
        Section {
            Picker("When it wants to click or type", selection: applied(\.autonomy)) {
                Text("Never let it. Only point and explain.").tag(AutonomyLevel.guideOnly)
                Text("Ask before every action").tag(AutonomyLevel.askAlways)
                Text("Ask once per app, and before sensitive actions").tag(AutonomyLevel.askSensitive)
            }.pickerStyle(.radioGroup)
        } footer: {
            Text("Sending, buying, deleting, sharing and running commands count as sensitive. Password fields and system prompts are always yours.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section { Toggle("Start the next queued task when one is done", isOn: applied(\.runQueue)) }
        Section("Shortcuts") {
            ForEach([(HotKeys.Action.talk, "Talk"), (.stop, "Stop"), (.pause, "Pause or resume"), (.approve, "Allow once")], id: \.0) { action, name in
                LabeledContent(name) {
                    Text(model.takenShortcuts.contains(action) ? "\(action.symbols) is used by another app" : action.symbols)
                }
            }
            LabeledContent("Stop while it is in control") { Text("Esc") }
        }
    }

    @ViewBuilder private var privacy: some View {
        Section {
            Picker("Share pictures of the screen", selection: applied(\.screenAccess)) {
                Text("Ask for each task").tag(ScreenAccess.askEachTask)
                Text("Always").tag(ScreenAccess.always)
                Text("Never").tag(ScreenAccess.never)
            }
        } footer: {
            Text("Pictures are taken only during a task and only when the model asks for one. Sidelight does not save them. "
                 + (model.preferences.provider == .demo ? "The demo takes none." : "They go to \(model.engine.model.destination)."))
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Apps it may never see or use") {
            ForEach(model.preferences.excludedApps, id: \.self) { id in
                HStack {
                    Text(Self.appName(id))
                    Spacer()
                    IconButton("Allow \(Self.appName(id))", "minus.circle") { model.preferences.excludedApps.removeAll { $0 == id }; model.applySettings() }
                }
            }
            Button("Add an app…", action: addApp)
        }
        Section("Permissions") { PermissionRows(model: model) }
    }

    static func appName(_ id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return FileManager.default.displayName(atPath: url.path) }
        return (Preferences.knownNames[id] ?? id) + " (not installed)"
    }

    private func addApp() {
        let open = NSOpenPanel()
        open.directoryURL = URL(filePath: "/Applications")
        open.allowedContentTypes = [.application]
        open.prompt = "Hide from Sidelight"
        guard open.runModal() == .OK, let id = open.url.flatMap(Bundle.init(url:))?.bundleIdentifier, !model.preferences.excludedApps.contains(id) else { return }
        model.preferences.excludedApps.append(id)
        model.applySettings()
    }

    private func applied<T>(_ path: ReferenceWritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { model.preferences[keyPath: path] }, set: { model.preferences[keyPath: path] = $0; model.applySettings() })
    }
}

/// Used in Settings and in onboarding.
struct ModelSettings: View {
    @Bindable var model: AppModel
    @State private var key = ""
    @State private var message: String?
    private static let models = [("claude-opus-5-6", "Claude Opus 5.6"), ("claude-sonnet-5-6", "Claude Sonnet 5.6 (half the price)"),
                                 ("claude-haiku-5-5", "Claude Haiku 5.5 (cheapest, least capable)"), ("claude-fable-5-2", "Claude Fable 5.2 (most expensive)")]

    var body: some View {
        Section {
            Picker("Provider", selection: Binding(get: { model.preferences.provider }, set: choose)) { ForEach(ProviderKind.allCases) { Text($0.title).tag($0) } }
            switch model.preferences.provider {
            case .free, .demo: EmptyView()
            case .cloudflare:
                TextField("Account ID", text: $model.preferences.cloudflareAccount, prompt: Text("32 letters and digits"))
                    .onChange(of: model.preferences.cloudflareAccount) { model.applyProvider() }
                Link("Get both from Workers AI, under Use REST API", destination: URL(string: "https://dash.cloudflare.com/?to=/:account/ai/workers-ai")!)
            case .gemini:
                Link("Get a free key from Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
            case .anthropic:
                Picker("Model", selection: $model.preferences.anthropicModel) {
                    ForEach(Self.models, id: \.0) { Text($0.1).tag($0.0) }
                }.onChange(of: model.preferences.anthropicModel) { model.applyProvider() }
                Picker("Effort", selection: $model.preferences.effort) {
                    ForEach(["low", "medium", "high"], id: \.self) { Text($0.capitalized).tag($0) }
                }.onChange(of: model.preferences.effort) { model.applyProvider() }
            case .compatible:
                TextField("Server address", text: $model.preferences.serverURL, prompt: Text("https://…/v1")).onSubmit { model.applyProvider() }
                TextField("Model", text: $model.preferences.serverModel, prompt: Text("The name your server uses")).onSubmit { model.applyProvider() }
                if LocalModelGuard.isTooSmall() {
                    Toggle("Allow a model to run on this Mac (may freeze it)", isOn: $model.preferences.allowHeavyLocalModel)
                        .onChange(of: model.preferences.allowHeavyLocalModel) { model.applyProvider() }
                }
                Button("Use this server") { model.applyProvider(); message = "Saved. Used from your next request." }
            }
        } footer: { Text(explanation).font(.callout).foregroundStyle(.secondary) }

        if model.preferences.keyHost != nil {
            Section {
                SecureField(model.keyStored ? "Replace the saved key" : "API key", text: $key).onSubmit(save)
                HStack {
                    Button("Save key", action: save).disabled(key.isEmpty)
                    if model.keyStored { Button("Remove key") { message = model.storeKey(nil) ?? "Key removed." } }
                    Spacer()
                    if let message { Text(message).foregroundStyle(.secondary) } else if model.keyStored { Text("A key is saved").foregroundStyle(.secondary) }
                }
            } footer: {
                Text("Kept in your Mac's Keychain and sent only to \(model.preferences.keyHost ?? "this server").").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func choose(_ provider: ProviderKind) {
        guard provider != model.preferences.provider else { return }
        model.preferences.provider = provider
        key = ""; message = nil
        model.applyProvider()
    }

    private var explanation: String {
        switch model.preferences.provider {
        case .free: "Nothing to set up. Qwen 3.8 runs on the computers of OVHcloud, a European cloud company, so it takes almost nothing from this Mac. Your requests and any pictures you allow go there, but not your notes. OVHcloud says it does not store them. The free service answers twice a minute and takes short requests, so longer tasks take a few minutes."
        case .cloudflare: "The same Qwen 3.8, on Cloudflare's computers and your own free account. There is no wait between requests, but there is a daily allowance, which starts again at midnight UTC. On Cloudflare's free plan, requests then stop and nothing is charged. Your requests and any pictures you allow go there, but not your notes."
        case .demo: "A fixed script in a practice window. Nothing is captured, sent or controlled."
        case .gemini: "The model runs on Google's computers, so it takes almost nothing from this Mac. It is free within Google's limits, as long as billing is off for the key's project. In return, Google may use your requests, notes and pictures to improve its products, and people there may see them, so keep private things off the screen. Google requires you to be 18 or older."
        case .anthropic: "The model runs on Anthropic's computers, so it takes almost nothing from this Mac. Requests, notes, and any pictures you allow go to Anthropic and are billed to your account there. Opus 5.6 and Fable 5.2 need an organisation that keeps data for 30 days."
        case .compatible: "Any service or computer that speaks the OpenAI chat format. The model needs to understand images and call tools. "
            + (LocalModelGuard.isTooSmall() ? "Models on this Mac are blocked, because it has too little memory for them." : "With a server on this Mac, nothing leaves it.")
        }
    }

    private func save() {
        guard !key.isEmpty else { return }
        message = model.storeKey(key) ?? "Key saved."
        key = ""
    }
}

struct PermissionRows: View {
    let model: AppModel

    var body: some View {
        ForEach(Permission.allCases) { permission in
            let status = model.permissions[permission] ?? .off
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: permission.symbol).frame(width: 22).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(permission.title)
                    Text(permission.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if status == .granted {
                    Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(Lamp.green)
                } else {
                    Button(status == .notAsked ? "Allow…" : "Turn on…") { Task { await permission.request(); model.refresh() } }
                }
            }
        }
        .task {
            // macOS does not announce these changes.
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(1.5)); model.refresh() }
        }
    }
}

extension Permission {
    var title: String {
        switch self { case .microphone: "Microphone"; case .speech: "Speech Recognition"; case .screen: "Screen Recording"; case .accessibility: "Accessibility" }
    }
    var symbol: String {
        switch self { case .microphone: "mic"; case .speech: "waveform"; case .screen: "rectangle.dashed.badge.record"; case .accessibility: "cursorarrow.click" }
    }
    var reason: String {
        switch self {
        case .microphone: "To hear you, only while the microphone button is lit."
        case .speech: "To turn what you say into text."
        case .screen: "To see the screen when a task needs it. It takes single pictures and never records. You may need to reopen Sidelight afterwards."
        case .accessibility: "To click and type, and to notice at once when you take over. It sees that you typed, not what you typed."
        }
    }
}
