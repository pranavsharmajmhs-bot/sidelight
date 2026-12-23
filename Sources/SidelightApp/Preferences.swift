import Foundation
import SidelightCore

enum ProviderKind: String, CaseIterable, Identifiable {
    case free, cloudflare, demo, gemini, anthropic, compatible
    var id: String { rawValue }
    var title: String {
        switch self {
        case .free: "Free cloud model (no account)"
        case .cloudflare: "Cloudflare (cloud, free account)"
        case .demo: "Demo (nothing is sent)"
        case .gemini: "Google Gemini (cloud, free)"
        case .anthropic: "Anthropic (cloud, paid)"
        case .compatible: "Another server (cloud or local)"
        }
    }
}

enum VoiceInput: String, CaseIterable, Identifiable {
    case onDevice, appleServers, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .onDevice: "On this Mac only"
        case .appleServers: "Apple's servers when needed"
        case .off: "Off"
        }
    }
}

/// Choices that survive a restart. API keys are not among them: those live in the Keychain.
@MainActor @Observable final class Preferences {
    var provider: ProviderKind { didSet { save("provider", provider.rawValue) } }
    var anthropicModel: String { didSet { save("anthropicModel", anthropicModel) } }
    var effort: String { didSet { save("effort", effort) } }
    var cloudflareAccount: String { didSet { save("cloudflareAccount", cloudflareAccount) } }
    var serverURL: String { didSet { save("serverURL", serverURL) } }
    var serverModel: String { didSet { save("serverModel", serverModel) } }

    /// Lets a model run on this Mac even though it has little memory.
    var allowHeavyLocalModel: Bool { didSet { save("allowHeavyLocalModel", allowHeavyLocalModel) } }

    var voiceInput: VoiceInput { didSet { save("voiceInput", voiceInput.rawValue) } }
    var handsFree: Bool { didSet { save("handsFree", handsFree) } }
    var muted: Bool { didSet { save("muted", muted) } }
    var voiceID: String { didSet { save("voiceID", voiceID) } }
    var speakProgress: Bool { didSet { save("speakProgress", speakProgress) } }

    var autonomy: AutonomyLevel { didSet { save("autonomy", autonomy.rawValue) } }
    var screenAccess: ScreenAccess { didSet { save("screenAccess", screenAccess.rawValue) } }
    var excludedApps: [String] { didSet { save("excludedApps", excludedApps) } }
    var runQueue: Bool { didSet { save("runQueue", runQueue) } }
    var onboarded: Bool { didSet { save("onboarded", onboarded) } }

    static let defaultExcluded = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
    ]

    static let knownNames = [
        "com.1password.1password": "1Password", "com.bitwarden.desktop": "Bitwarden",
        "com.dashlane.dashlanephonefinal": "Dashlane", "org.keepassxc.keepassxc": "KeePassXC",
    ]

    @ObservationIgnored private let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func text(_ key: String, _ fallback: String) -> String { defaults.string(forKey: key) ?? fallback }
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        provider = ProviderKind(rawValue: text("provider", "")) ?? .free
        anthropicModel = text("anthropicModel", "claude-opus-5-6")
        effort = text("effort", "medium")
        cloudflareAccount = text("cloudflareAccount", "")
        serverURL = text("serverURL", "")
        serverModel = text("serverModel", "")
        allowHeavyLocalModel = flag("allowHeavyLocalModel", false)
        voiceInput = VoiceInput(rawValue: text("voiceInput", "")) ?? .onDevice
        handsFree = flag("handsFree", false)
        muted = flag("muted", false)
        voiceID = text("voiceID", "")
        speakProgress = flag("speakProgress", true)
        autonomy = AutonomyLevel(rawValue: text("autonomy", "")) ?? .askSensitive
        screenAccess = ScreenAccess(rawValue: text("screenAccess", "")) ?? .askEachTask
        excludedApps = defaults.stringArray(forKey: "excludedApps") ?? Self.defaultExcluded
        runQueue = flag("runQueue", false)
        onboarded = flag("onboarded", false)
    }

    /// Stores another provider than the current one, for the next launch.
    func keepForNextLaunch(_ kind: ProviderKind) { save("provider", kind.rawValue) }

    private func save(_ key: String, _ value: Any) { defaults.set(value, forKey: key) }

    var engineSettings: EngineSettings {
        EngineSettings(autonomy: autonomy, screenAccess: screenAccess, speakProgress: speakProgress,
                       runQueueAutomatically: runQueue, excludedApps: Set(excludedApps))
    }

    /// The server whose key is used, or nil for the demo.
    var keyHost: String? {
        switch provider {
        case .free, .demo: nil
        case .cloudflare: CompactProvider.cloudflareHost
        case .gemini: OpenAICompatibleProvider.geminiHost
        case .anthropic: "api.anthropic.com"
        case .compatible: URL(string: serverURL)?.host()
        }
    }
}
