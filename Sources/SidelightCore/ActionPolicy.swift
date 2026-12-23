import Foundation

public enum AutonomyLevel: String, Sendable, Codable, CaseIterable {
    /// May look and draw, never sends input.
    case guideOnly
    /// Asks before every action.
    case askAlways
    /// Asks once per app and task, and before each sensitive action.
    case askSensitive
}

public struct Confirmation: Sendable, Equatable {
    public let title: String
    public let detail: String
    /// Set when one approval may cover similar steps for the rest of this task. Nil means approve once only.
    public let grantKey: String?
    public init(title: String, detail: String, grantKey: String? = nil) {
        self.title = title; self.detail = detail; self.grantKey = grantKey
    }
}

public enum PolicyDecision: Sendable, Equatable { case allow, confirm(Confirmation), deny(String) }

/// Decides whether an input action may go ahead. It judges what the accessibility tree reports about the real target
/// and never relies on the model's own description, since that can be wrong or influenced by on-screen text.
public struct ActionPolicy: Sendable {
    public var level: AutonomyLevel
    /// Bundle ids the user has put off limits. They are also left out of screenshots.
    public var excludedApps: Set<String>
    public init(level: AutonomyLevel = .askSensitive, excludedApps: Set<String> = []) {
        self.level = level; self.excludedApps = excludedApps
    }

    static let sensitiveWords: Set<String> = [
        "send", "submit", "post", "publish", "share", "reply", "forward", "tweet", "invite", "upload", "call",
        "buy", "purchase", "pay", "order", "checkout", "subscribe", "donate", "transfer", "withdraw", "trade", "sell", "book",
        "delete", "remove", "erase", "trash", "discard", "reset", "format", "overwrite", "replace", "unsubscribe", "uninstall",
        "confirm", "approve", "authorize", "authorise", "allow", "accept", "agree", "grant", "sign", "merge", "deploy",
        "install", "disable", "deactivate", "revoke", "block", "shutdown", "restart", "logout",
    ]
    static let sensitivePhrases = ["place order", "check out", "log out", "sign out", "shut down", "turn off", "don't save", "don’t save", "empty bin"]
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "com.apple.ScriptEditor2", "com.apple.Automator",
    ]
    static let messengers: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp", "com.microsoft.teams2",
        "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop",
    ]
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]
    static let systemPrompts: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent",
        "com.apple.LocalAuthentication.UIAgent", "com.apple.systemuiserver.securityagent",
    ]
    static let settingsControls: Set<String> = ["AXCheckBox", "AXSwitch", "AXButton", "AXPopUpButton", "AXRadioButton", "AXSlider"]

    public static func isSensitive(label: String?) -> Bool {
        guard let label = label?.lowercased() else { return false }
        if sensitivePhrases.contains(where: label.contains) { return true }
        return label.split { !$0.isLetter }.contains { sensitiveWords.contains(String($0)) }
    }

    /// `targets` holds every control the action touches; nil entries could not be identified.
    public func decide(_ action: AssistantAction, targets: [TargetInfo?], grants: Set<String>) -> PolicyDecision {
        guard action.takesControl else { return .allow }
        if level == .guideOnly { return .deny("The user has set Sidelight to guide only. Draw on the screen and explain instead.") }

        if case .key(let chord, _) = action, Self.isReserved(chord) {
            return .deny("That shortcut controls Sidelight itself and is reserved for the user.")
        }
        for case let target? in targets {
            if target.isSidelight { return .deny("Sidelight cannot operate its own controls.") }
            if let id = target.bundleID, Self.systemPrompts.contains(id) {
                return .deny("This is a system permission or password prompt. Only the user may answer it.")
            }
            if let id = target.bundleID, excludedApps.contains(id) {
                return .deny("The user has put \(target.appName) off limits. It is hidden from screenshots and may not be used.")
            }
            if target.isSecureField, action.entersText {
                return .deny("This is a password field. Ask the user to type it.")
            }
        }
        if case .move = action { return .allow }

        if let reason = sensitiveReason(action, targets) {
            return .confirm(Confirmation(title: reason, detail: describe(action, targets)))
        }
        if level == .askAlways {
            return .confirm(Confirmation(title: "\(action.request)?", detail: describe(action, targets)))
        }
        if case .scroll = action { return .allow }

        for target in targets {
            guard let target else {
                let key = "unidentified"
                if grants.contains(key) { continue }
                return .confirm(Confirmation(title: "\(action.request) on something unidentified?",
                                             detail: "macOS did not say which app or control this is.", grantKey: key))
            }
            let appKey = "app:\(target.appKey)"
            if !grants.contains(appKey) {
                return .confirm(Confirmation(title: "Use \(target.appName)?", detail: describe(action, targets), grantKey: appKey))
            }
            if case .click = action, target.label == nil {
                let key = "unlabelled:\(target.appKey)"
                if !grants.contains(key) {
                    return .confirm(Confirmation(title: "Click an unlabelled control in \(target.appName)?",
                                                 detail: "\(target.appName) does not say what this control does, so check where the pointer is.",
                                                 grantKey: key))
                }
            }
        }
        return .allow
    }

    static func isReserved(_ chord: KeyChord) -> Bool {
        guard chord.modifiers.isSuperset(of: [.control, .option]) else { return false }
        return [.named(.space), .character("."), .character("p"), .character("y")].contains(chord.key)
    }

    private func sensitiveReason(_ action: AssistantAction, _ targets: [TargetInfo?]) -> String? {
        let known = targets.compactMap { $0 }
        let ids = Set(known.compactMap(\.bundleID))
        switch action {
        case .click, .drag:
            if let hit = known.first(where: { Self.isSensitive(label: $0.label) }) {
                return "\(action.request) “\(hit.label ?? "")” in \(hit.appName)?"
            }
            if known.contains(where: { $0.bundleID == "com.apple.systempreferences" && Self.settingsControls.contains($0.role ?? "") }) {
                return "Change a system setting?"
            }
        case .type(let text):
            if text.contains(where: \.isNewline) { return returnReason(known, ids) }
        case .key(let chord, _):
            if chord.key == .named(.return) || chord.key == .named(.space) {
                if let hit = known.first(where: { $0.role == "AXButton" && Self.isSensitive(label: $0.label) }) {
                    return "Press “\(hit.label ?? "")” in \(hit.appName)?"
                }
            }
            // In terminals and many text fields, these control characters do what Return does.
            if chord.modifiers == [.control], [.character("m"), .character("j"), .character("o")].contains(chord.key),
               let reason = returnReason(known, ids) { return reason }
            if chord.key == .named(.return) {
                if !chord.modifiers.isEmpty { return "Press \(chord)? It often sends or submits." }
                return returnReason(known, ids)
            }
            let risky: Set<KeyChord> = [
                KeyChord(.named(.delete), [.command]), KeyChord(.named(.delete), [.command, .shift]),
                KeyChord(.named(.delete), [.command, .option]), KeyChord(.character("d"), [.command, .shift]),
                KeyChord(.character("q"), [.command, .shift]), KeyChord(.character("q"), [.command, .control]),
                KeyChord(.named(.escape), [.command, .option]),
            ]
            if risky.contains(chord) { return "Press \(chord)? It can send, delete or log out." }
        default: break
        }
        return nil
    }

    private func returnReason(_ known: [TargetInfo], _ ids: Set<String>) -> String? {
        if !ids.isDisjoint(with: Self.terminals) { return "Run this command?" }
        if let app = known.first(where: { Self.messengers.contains($0.bundleID ?? "") }) { return "Press Return in \(app.appName)? It may send a message." }
        if let app = known.first(where: { Self.browsers.contains($0.bundleID ?? "") && $0.role == "AXTextArea" }) {
            return "Press Return in this text box in \(app.appName)? It may send or post."
        }
        if let hit = known.first(where: { Self.isSensitive(label: $0.defaultButton) }) {
            return "Press “\(hit.defaultButton ?? "")” in \(hit.appName)?"
        }
        return nil
    }

    private func describe(_ action: AssistantAction, _ targets: [TargetInfo?]) -> String {
        let place = targets.compactMap { $0 }.last.map { t in t.label.map { "“\($0.prefix(80))” in \(t.appName)" } ?? t.appName }
        switch action {
        case .type(let text): return "Type “\(text.prefix(200))\(text.count > 200 ? "…" : "")”" + (place.map { " into \($0)" } ?? "")
        default: return "Next step: " + action.request.lowercasedFirst + (place.map { " on \($0)" } ?? "")
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

extension AssistantAction {
    /// The action worded as something to agree to.
    var request: String {
        switch self {
        case .click(let b, let n, _, _): n == 2 ? "Double-click" : n == 3 ? "Triple-click" : b == .right ? "Right-click" : "Click"
        case .drag: "Drag"
        case .scroll(let d, _, _, _): "Scroll \(d.rawValue)"
        case .type(let t): "Type \(t.count) character\(t.count == 1 ? "" : "s")"
        case .key(let c, let n): "Press \(c)" + (n > 1 ? " \(n) times" : "")
        case .openApp(let n): "Open \(n)"
        default: summary
        }
    }

    var entersText: Bool {
        switch self {
        case .type: true
        case .key(let chord, _): if case .character = chord.key { chord.modifiers.isSubset(of: .shift) } else { false }
        default: false
        }
    }
}
