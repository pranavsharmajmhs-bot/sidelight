import AppKit
import SidelightCore

/// Watches for the user's own mouse and keyboard with a listen-only event tap, and tells the control gate.
///
/// It runs on its own thread, so takeover works even when the interface is busy. It notes only that input happened
/// and how far the pointer moved. It never reads which key was pressed, apart from checking for Escape, and keeps nothing.
public final class UserInputMonitor: @unchecked Sendable {
    private let gate: ControlGate
    private let onEscape: @Sendable () -> Void
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var ownFrames: [CGRect] = []
    private var ownHasFocus = false

    public init(gate: ControlGate, onEscape: @escaping @Sendable () -> Void) { self.gate = gate; self.onEscape = onEscape }

    public var isActive: Bool { lock.withLock { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false } }

    /// Where Sidelight's own panel is, in global top-left points. Using it is not taking over.
    public func setOwnInterface(frames: [CGRect], hasFocus: Bool) { lock.withLock { ownFrames = frames; ownHasFocus = hasFocus } }

    /// Safe to call repeatedly. Does nothing until Accessibility is allowed.
    public func startIfPossible() {
        guard !isActive, AXIsProcessTrusted() else { return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                    .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
                                           callback: { _, type, event, info in
            Unmanaged<UserInputMonitor>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        lock.withLock { tap = port }
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        thread.name = "Sidelight input monitor"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Input may have been missed while the tap was off, so hand control back to be safe.
            gate.pause(.userTookOver)
            if let tap = lock.withLock({ tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != MacEventPoster.tag else { return }
        let (frames, focused) = lock.withLock { (ownFrames, ownHasFocus) }
        if type == .keyDown {
            if focused { return }
            if event.getIntegerValueField(.keyboardEventKeycode) == 53, gate.current == .running {
                gate.stop()
                onEscape()
                return
            }
            return gate.noteUserInput(.key)
        }
        if frames.contains(where: { $0.contains(event.location) }) { return }
        switch type {
        case .scrollWheel: gate.noteUserInput(.scroll)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: gate.noteUserInput(.click)
        default:
            // Deltas come from the device, so they are not confused by the pointer jumping to where Sidelight moved it.
            let dx = event.getDoubleValueField(.mouseEventDeltaX), dy = event.getDoubleValueField(.mouseEventDeltaY)
            gate.noteUserInput(.pointer(distance: hypot(dx, dy)))
        }
    }
}
