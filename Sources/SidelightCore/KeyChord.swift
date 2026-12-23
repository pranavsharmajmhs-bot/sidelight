import Foundation

public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = KeyModifiers(rawValue: 1)
    public static let option = KeyModifiers(rawValue: 2)
    public static let control = KeyModifiers(rawValue: 4)
    public static let shift = KeyModifiers(rawValue: 8)

    static func named(_ token: String) -> KeyModifiers? {
        switch token.lowercased() {
        case "cmd", "command", "super", "meta", "win", "windows": .command
        case "alt", "option", "opt": .option
        case "ctrl", "control": .control
        case "shift": .shift
        default: nil
        }
    }

    /// Parses "shift" or "cmd+shift". Returns nil if any part is not a modifier.
    public static func parse(_ text: String) -> KeyModifiers? {
        var result: KeyModifiers = []
        for token in text.split(separator: "+") {
            guard let m = named(token.trimmingCharacters(in: .whitespaces)) else { return nil }
            result.insert(m)
        }
        return result
    }

    public var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

public enum Key: Sendable, Hashable {
    case character(Character)
    case named(NamedKey)
}

public enum NamedKey: String, Sendable, Hashable, CaseIterable {
    case `return`, tab, space, delete, forwardDelete, escape
    case left, right, up, down, home, end, pageUp, pageDown
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    static let aliases: [String: NamedKey] = [
        "enter": .return, "kp_enter": .return, "backspace": .delete, "esc": .escape,
        "del": .forwardDelete, "forward_delete": .forwardDelete, "arrowleft": .left, "arrowright": .right,
        "arrowup": .up, "arrowdown": .down, "page_up": .pageUp, "page_down": .pageDown,
        "prior": .pageUp, "next": .pageDown, "pageup": .pageUp, "pagedown": .pageDown,
    ]
}

public struct KeyChord: Sendable, Hashable, CustomStringConvertible {
    public let key: Key
    public let modifiers: KeyModifiers

    public init(_ key: Key, _ modifiers: KeyModifiers = []) { self.key = key; self.modifiers = modifiers }

    public static func parse(_ text: String) -> KeyChord? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed == "+" { return KeyChord(.character("+")) }
        var tokens = trimmed.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        if trimmed.hasSuffix("++") { tokens = Array(tokens.dropLast(2)) + ["+"] }
        guard let last = tokens.popLast(), !last.isEmpty else { return nil }
        var modifiers: KeyModifiers = []
        for token in tokens {
            guard let m = KeyModifiers.named(token) else { return nil }
            modifiers.insert(m)
        }
        if last.count == 1, let ch = last.first {
            if ch.isUppercase, modifiers.isEmpty { modifiers.insert(.shift) }
            return KeyChord(.character(Character(ch.lowercased())), modifiers)
        }
        let lower = last.lowercased()
        if let named = NamedKey.aliases[lower] ?? NamedKey(rawValue: lower) { return KeyChord(.named(named), modifiers) }
        return nil
    }

    public var description: String {
        switch key {
        case .character(let c): modifiers.symbols + String(c).uppercased()
        case .named(let n): modifiers.symbols + n.rawValue.capitalized
        }
    }
}
