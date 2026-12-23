import Foundation

/// Splits streaming text into sentences, so speech can start before the whole reply has arrived.
public struct SentenceChunker: Sendable {
    private var buffer = ""
    public init() {}

    public mutating func push(_ text: String) -> [String] {
        buffer += text
        var out: [String] = []
        while let end = boundary() {
            let sentence = buffer[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(buffer[end...])
            if !sentence.isEmpty { out.append(sentence) }
        }
        return out
    }

    public mutating func finish() -> String? {
        defer { buffer = "" }
        let rest = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    /// A sentence ends at . ! ? or … followed by a space, or at a line break. "3.5" and "e.g." do not end one.
    private func boundary() -> String.Index? {
        var i = buffer.startIndex
        while i < buffer.endIndex {
            let next = buffer.index(after: i)
            if buffer[i].isNewline { return next }
            if ".!?…".contains(buffer[i]), next < buffer.endIndex, buffer[next].isWhitespace {
                let word = buffer[..<i].split(whereSeparator: \.isWhitespace).last.map(String.init)?.lowercased() ?? ""
                let abbreviation = buffer[i] == "." && (["e.g", "i.e", "mr", "mrs", "ms", "dr", "vs", "etc"].contains(word))
                if !abbreviation { return next }
            }
            i = next
        }
        return nil
    }
}

public enum VoiceCommand: String, Sendable, Equatable {
    case stop, pause, resume

    /// Matches only when the whole utterance is a command, so "stop the timer at five" stays an ordinary request.
    public static func match(_ utterance: String) -> VoiceCommand? {
        var words = utterance.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        words.removeAll { ["please", "now", "okay", "ok", "hey", "sidelight", "it", "that"].contains($0) }
        let unique = words.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        switch unique.joined(separator: " ") {
        case "stop", "cancel", "abort", "stop talking", "be quiet", "never mind", "nevermind": return .stop
        case "pause", "wait", "hold on", "hang on", "wait a second", "wait a minute": return .pause
        case "resume", "continue", "carry on", "keep going", "go on", "go ahead": return .resume
        default: return nil
        }
    }
}

/// Tells the user's voice apart from the assistant's own voice picked up by the microphone.
public enum EchoFilter {
    /// True when most of what was heard is in what was just spoken.
    public static func isEcho(heard: String, spoken: String) -> Bool {
        let heardWords = words(heard)
        guard !heardWords.isEmpty else { return true }
        let spokenWords = Set(words(spoken))
        let overlap = heardWords.filter(spokenWords.contains).count
        return Double(overlap) / Double(heardWords.count) >= 0.6
    }

    /// How many words at the start of `heard` belong to `spoken`.
    public static func leadingEcho(heard: String, spoken: String) -> Int {
        let spokenWords = Set(words(spoken))
        return heard.split(whereSeparator: \.isWhitespace).prefix { words(String($0)).allSatisfy(spokenWords.contains) }.count
    }

    static func words(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
}
