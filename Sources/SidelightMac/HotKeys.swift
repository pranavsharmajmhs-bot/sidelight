import Carbon.HIToolbox
import Foundation

/// System-wide shortcuts through RegisterEventHotKey, which needs no permission and sees no other keys.
@MainActor public final class HotKeys {
    public enum Action: UInt32, CaseIterable, Sendable {
        case talk = 1, stop, pause, approve
        var key: Int {
            switch self { case .talk: kVK_Space; case .stop: kVK_ANSI_Period; case .pause: kVK_ANSI_P; case .approve: kVK_ANSI_Y }
        }
        public var symbols: String {
            switch self { case .talk: "⌃⌥Space"; case .stop: "⌃⌥."; case .pause: "⌃⌥P"; case .approve: "⌃⌥Y" }
        }
    }

    private var references: [EventHotKeyRef] = []
    private let handler: (Action) -> Void
    /// Shortcuts another app had already taken.
    public private(set) var unavailable: [Action] = []

    public init(handler: @escaping (Action) -> Void) {
        self.handler = handler
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, info in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            // Hot key events are delivered on the main thread.
            MainActor.assumeIsolated {
                let me = Unmanaged<HotKeys>.fromOpaque(info!).takeUnretainedValue()
                if let action = Action(rawValue: id.id) { me.handler(action) }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        for action in Action.allCases {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(action.key), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5344_4C54, id: action.rawValue),
                                             GetApplicationEventTarget(), 0, &reference)
            if status == noErr, let reference { references.append(reference) } else { unavailable.append(action) }
        }
    }
}
