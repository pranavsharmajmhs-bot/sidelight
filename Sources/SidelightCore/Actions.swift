import CoreGraphics
import Foundation

public enum MouseButton: String, Sendable, Hashable { case left, right, middle }
public enum ScrollDirection: String, Sendable, Hashable { case up, down, left, right }
public enum InkColor: String, Sendable, CaseIterable, Hashable { case amber, red, green, blue }
public enum EraseTarget: Sendable, Equatable { case all, ids([String]), region(CGRect) }
public enum TaskOutcome: String, Sendable { case done, blocked }

/// Everything a model may ask for. Coordinates are in pixels of the latest screenshot until the engine maps them.
public enum AssistantAction: Sendable, Equatable {
    case screenshot
    case zoom(CGRect)
    case click(MouseButton, count: Int, at: CGPoint?, KeyModifiers)
    case drag(from: CGPoint, to: CGPoint, KeyModifiers)
    case move(CGPoint)
    case cursorPosition
    case scroll(ScrollDirection, amount: Int, at: CGPoint?, KeyModifiers)
    case type(String)
    case key(KeyChord, times: Int)
    case wait(Double)
    case switchDisplay(UInt32)
    case openApp(String)
    case drawLabel(CGPoint, String, InkColor)
    case drawStroke([CGPoint], InkColor)
    case drawBox(CGRect, InkColor)
    case erase(EraseTarget)
    case saveNote(String)
    case queueTask(String)
    case finishTask(TaskOutcome, String)
    case requestApproval(String)

    /// True for actions that send input to other apps. These pass the policy, the control gate and the staleness check.
    public var takesControl: Bool {
        switch self {
        case .click, .drag, .move, .scroll, .type, .key, .openApp: true
        default: false
        }
    }

    /// Plain-language description for the overlay and the activity log.
    public var summary: String {
        switch self {
        case .screenshot: "Looking at the screen"
        case .zoom: "Looking closer"
        case .click(let b, let n, _, _):
            n == 2 ? "Double-clicking" : n == 3 ? "Triple-clicking" : b == .right ? "Right-clicking" : "Clicking"
        case .drag: "Dragging"
        case .move: "Moving the pointer"
        case .cursorPosition: "Checking the pointer"
        case .scroll(let d, _, _, _): "Scrolling \(d.rawValue)"
        case .type(let t): "Typing \(t.count) character\(t.count == 1 ? "" : "s")"
        case .key(let c, let n): "Pressing \(c)" + (n > 1 ? " ×\(n)" : "")
        case .wait: "Waiting a moment"
        case .switchDisplay: "Switching display"
        case .openApp(let n): "Opening \(n)"
        case .drawLabel, .drawStroke, .drawBox: "Drawing on the screen"
        case .erase: "Erasing drawings"
        case .saveNote: "Saving a note"
        case .queueTask: "Adding to the queue"
        case .finishTask: "Finishing up"
        case .requestApproval: "Asking for approval"
        }
    }
}

public struct ActionParseError: Error, Sendable, Equatable, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Validates raw tool input. Model output is untrusted, so anything malformed becomes an error the model can read.
public enum ActionParser {
    public static let maxTypedCharacters = 4_000
    public static let maxStrokePoints = 200

    public static func parse(name: String, input: JSONValue) throws -> AssistantAction {
        switch name {
        case "screenshot": return .screenshot
        case "zoom": return .zoom(try rect(input, "region"))
        case "left_click": return .click(.left, count: 1, at: try optionalPoint(input), try modifiers(input))
        case "right_click": return .click(.right, count: 1, at: try optionalPoint(input), try modifiers(input))
        case "middle_click": return .click(.middle, count: 1, at: try optionalPoint(input), try modifiers(input))
        case "double_click": return .click(.left, count: 2, at: try optionalPoint(input), try modifiers(input))
        case "triple_click": return .click(.left, count: 3, at: try optionalPoint(input), try modifiers(input))
        case "left_click_drag":
            return .drag(from: try point(input, "start_coordinate"), to: try point(input, "coordinate"), try modifiers(input))
        case "mouse_move": return .move(try point(input, "coordinate"))
        case "cursor_position": return .cursorPosition
        case "scroll":
            guard let d = ScrollDirection(rawValue: try string(input, "scroll_direction")) else {
                throw ActionParseError(message: "scroll_direction must be up, down, left or right.")
            }
            let amount = min(max(input["scroll_amount"]?.intValue ?? 3, 1), 50)
            return .scroll(d, amount: amount, at: try optionalPoint(input), try modifiers(input))
        case "type":
            let text = try string(input, "text")
            guard text.count <= maxTypedCharacters else {
                throw ActionParseError(message: "Type at most \(maxTypedCharacters) characters per call.")
            }
            return .type(text)
        case "key":
            let text = try string(input, "text")
            guard let chord = KeyChord.parse(text) else {
                throw ActionParseError(message: "Unknown key '\(text)'. Use names such as Return, Escape or cmd+s.")
            }
            return .key(chord, times: min(max(input["repeat"]?.intValue ?? 1, 1), 100))
        case "wait": return .wait(min(max(input["duration"]?.doubleValue ?? 1, 0), 10))
        case "switch_display":
            guard let id = input["display_id"]?.intValue, let value = UInt32(exactly: id) else {
                throw ActionParseError(message: "display_id must be one of the listed display numbers.")
            }
            return .switchDisplay(value)
        case "open_app": return .openApp(try string(input, "name", max: 100))
        case "draw_label":
            return .drawLabel(try point(input, "coordinate"), try string(input, "text", max: 120), color(input))
        case "draw_stroke":
            guard let raw = input["points"]?.arrayValue, raw.count >= 2, raw.count <= maxStrokePoints else {
                throw ActionParseError(message: "points needs between 2 and \(maxStrokePoints) [x, y] pairs.")
            }
            return .drawStroke(try raw.map { try pair($0, "points") }, color(input))
        case "draw_box": return .drawBox(try rect(input, "region"), color(input))
        case "erase":
            if let ids = input["ids"]?.arrayValue { return .erase(.ids(ids.compactMap(\.stringValue))) }
            if input["region"] != nil { return .erase(.region(try rect(input, "region"))) }
            return .erase(.all)
        case "save_note": return .saveNote(try string(input, "text", max: 2_000))
        case "queue_task": return .queueTask(try string(input, "title", max: 500))
        case "finish_task":
            guard let outcome = TaskOutcome(rawValue: try string(input, "outcome")) else {
                throw ActionParseError(message: "outcome must be done or blocked.")
            }
            return .finishTask(outcome, input["summary"]?.stringValue ?? "")
        case "request_approval": return .requestApproval(try string(input, "summary", max: 500))
        default: throw ActionParseError(message: "Unknown tool '\(name)'.")
        }
    }

    private static func string(_ v: JSONValue, _ key: String, max: Int = .max) throws -> String {
        guard let s = v[key]?.stringValue, !s.isEmpty else { throw ActionParseError(message: "Missing text field '\(key)'.") }
        guard s.count <= max else { throw ActionParseError(message: "'\(key)' is longer than \(max) characters.") }
        return s
    }

    private static func pair(_ v: JSONValue, _ key: String) throws -> CGPoint {
        guard let a = v.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue else {
            throw ActionParseError(message: "'\(key)' must hold [x, y] numbers.")
        }
        return CGPoint(x: x, y: y)
    }

    private static func point(_ v: JSONValue, _ key: String) throws -> CGPoint {
        guard let raw = v[key] else { throw ActionParseError(message: "Missing '\(key)'.") }
        return try pair(raw, key)
    }

    private static func optionalPoint(_ v: JSONValue) throws -> CGPoint? {
        guard let raw = v["coordinate"], raw != .null else { return nil }
        return try pair(raw, "coordinate")
    }

    private static func rect(_ v: JSONValue, _ key: String) throws -> CGRect {
        guard let a = v[key]?.arrayValue?.compactMap(\.doubleValue), a.count == 4, a[2] > a[0], a[3] > a[1] else {
            throw ActionParseError(message: "'\(key)' must be [x0, y0, x1, y1] with x1 > x0 and y1 > y0.")
        }
        return CGRect(x: a[0], y: a[1], width: a[2] - a[0], height: a[3] - a[1])
    }

    private static func modifiers(_ v: JSONValue) throws -> KeyModifiers {
        guard let text = v["text"]?.stringValue, !text.isEmpty else { return [] }
        guard let m = KeyModifiers.parse(text) else {
            throw ActionParseError(message: "'text' may only hold modifier keys here, such as shift or cmd+shift.")
        }
        return m
    }

    private static func color(_ v: JSONValue) -> InkColor {
        v["color"]?.stringValue.flatMap(InkColor.init(rawValue:)) ?? .amber
    }
}
