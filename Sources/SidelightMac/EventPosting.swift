import AppKit
import Carbon.HIToolbox
import CoreGraphics
import SidelightCore

/// Sends Quartz events. Each one carries a tag, so that the input monitor can tell it from the user's own.
public final class MacEventPoster: EventPoster, @unchecked Sendable {
    /// "SIDELITE" in ASCII.
    public static let tag: Int64 = 0x5349_4445_4C49_5445

    private let source: CGEventSource?
    private let keyMap = KeyMap()
    private let canDetectUser: @Sendable () -> Bool

    /// `canDetectUser` says whether takeover detection is working. Without it no input is sent.
    @MainActor public init(canDetectUser: @escaping @Sendable () -> Bool) {
        self.canDetectUser = canDetectUser
        // A private source does not mix in modifier keys the user happens to hold.
        source = CGEventSource(stateID: .privateState)
        source?.userData = Self.tag
        // By default macOS ignores the real mouse and keyboard for a moment after a synthetic event.
        // The user must never be locked out, not even briefly.
        source?.localEventsSuppressionInterval = 0
        keyMap.refresh()
        DistributedNotificationCenter.default().addObserver(forName: .init(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                                            object: nil, queue: .main) { [keyMap] _ in keyMap.refresh() }
    }

    public var isPermitted: Bool { AXIsProcessTrusted() && canDetectUser() }
    public var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    public func post(_ event: InputEvent) throws {
        guard let cg = make(event) else { throw InputError.failed("macOS could not create the input event.") }
        cg.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        cg.post(tap: .cghidEventTap)
    }

    private func make(_ event: InputEvent) -> CGEvent? {
        switch event {
        case .move(let p):
            return CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
        case .button(let button, let down, let p, let count, let modifiers):
            let (type, cgButton): (CGEventType, CGMouseButton) = switch button {
            case .left: (down ? .leftMouseDown : .leftMouseUp, .left)
            case .right: (down ? .rightMouseDown : .rightMouseUp, .right)
            case .middle: (down ? .otherMouseDown : .otherMouseUp, .center)
            }
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: cgButton)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            e?.flags = modifiers.flags
            return e
        case .drag(_, let p):
            return CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)
        case .scroll(let direction, let lines, let p, let modifiers):
            let step = Int32(lines * 3)
            let (y, x): (Int32, Int32) = switch direction {
            case .up: (step, 0)
            case .down: (-step, 0)
            case .left: (0, step)
            case .right: (0, -step)
            }
            let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)
            e?.location = p
            e?.flags = modifiers.flags
            return e
        case .key(let chord, let down):
            guard let (code, shift) = keyMap.code(for: chord.key) else { return nil }
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = (shift ? chord.modifiers.union(.shift) : chord.modifiers).flags
            return e
        case .text(let text):
            // Carries the characters themselves, so it works on every keyboard layout.
            let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            let units = Array(text.utf16)
            e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            e?.flags = []
            return e
        }
    }
}

private extension KeyModifiers {
    var flags: CGEventFlags {
        var f: CGEventFlags = []
        if contains(.command) { f.insert(.maskCommand) }
        if contains(.option) { f.insert(.maskAlternate) }
        if contains(.control) { f.insert(.maskControl) }
        if contains(.shift) { f.insert(.maskShift) }
        return f
    }
}

/// Finds the physical key for a character on the current keyboard layout.
final class KeyMap: @unchecked Sendable {
    private let lock = NSLock()
    private var characters: [Character: (CGKeyCode, Bool)] = [:]

    private static let named: [NamedKey: Int] = [
        .return: kVK_Return, .tab: kVK_Tab, .space: kVK_Space, .delete: kVK_Delete, .forwardDelete: kVK_ForwardDelete,
        .escape: kVK_Escape, .left: kVK_LeftArrow, .right: kVK_RightArrow, .up: kVK_UpArrow, .down: kVK_DownArrow,
        .home: kVK_Home, .end: kVK_End, .pageUp: kVK_PageUp, .pageDown: kVK_PageDown,
        .f1: kVK_F1, .f2: kVK_F2, .f3: kVK_F3, .f4: kVK_F4, .f5: kVK_F5, .f6: kVK_F6, .f7: kVK_F7, .f8: kVK_F8,
        .f9: kVK_F9, .f10: kVK_F10, .f11: kVK_F11, .f12: kVK_F12,
    ]

    func code(for key: Key) -> (CGKeyCode, Bool)? {
        switch key {
        case .named(let n): Self.named[n].map { (CGKeyCode($0), false) }
        case .character(let c): lock.withLock { characters[c] }
        }
    }

    /// Text Input Sources must be used on the main thread.
    func refresh() {
        guard let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var found: [Character: (CGKeyCode, Bool)] = [:]
        data.withUnsafeBytes { raw in
            guard let keyboard = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for shift in [false, true] {
                for code in 0..<UInt16(128) {
                    var dead: UInt32 = 0, length = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    let modifiers = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
                    guard UCKeyTranslate(keyboard, code, UInt16(kUCKeyActionDisplay), modifiers, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &units) == noErr, length > 0,
                          let c = String(utf16CodeUnits: units, count: length).first, found[c] == nil else { continue }
                    found[c] = (CGKeyCode(code), shift)
                }
            }
        }
        lock.withLock { characters = found }
    }
}
