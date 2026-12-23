import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SidelightCore

/// Asks the accessibility tree what is under a point or has the keyboard focus. Field contents are never read.
public final class MacInspector: TargetInspector, @unchecked Sendable {
    private let queue = DispatchQueue(label: "sidelight.inspect", qos: .userInitiated)
    private let lock = NSLock()
    private var ownFrames: [CGRect] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init() {}
    public func setOwnInterface(frames: [CGRect]) { lock.withLock { ownFrames = frames } }

    public func target(at point: CGPoint) async -> TargetInfo? { await onQueue { self.lookup(point) } }
    public func focused() async -> TargetInfo? { await onQueue { self.lookupFocus() } }

    private func onQueue(_ work: @escaping @Sendable () -> TargetInfo?) async -> TargetInfo? {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    private func lookup(_ point: CGPoint) -> TargetInfo? {
        if lock.withLock({ ownFrames }).contains(where: { $0.contains(point) }) {
            return TargetInfo(appName: "Sidelight", isSidelight: true)
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.8)
        var element = hit(system, point)
        if element == nil || pid(element!) == ownPID {
            // Our click-through drawing layer may be in the way. Ask the top ordinary window's app directly.
            guard let owner = topWindowOwner(at: point) else { return nil }
            let app = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(app, 0.8)
            guard let below = hit(app, point) else { return describe(owner) }
            element = below
        }
        return element.flatMap { info(for: $0) }
    }

    private func lookupFocus() -> TargetInfo? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.8)
        guard let element = child(system, kAXFocusedUIElementAttribute) else {
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return describe(app.processIdentifier)
        }
        guard var target = info(for: element, climb: false) else { return nil }
        if let window = child(element, kAXWindowAttribute), let button = child(window, kAXDefaultButtonAttribute) {
            target.defaultButton = label(of: button)
        }
        // Set while any app is taking a password. Terminals can keep it on all the time by choice.
        if IsSecureEventInputEnabled(), target.bundleID != "com.apple.Terminal", target.bundleID != "com.googlecode.iterm2" {
            target.isSecureField = true
        }
        return target
    }

    private func info(for element: AXUIElement, climb: Bool = true) -> TargetInfo? {
        guard var target = describe(pid(element)) else { return nil }
        var current = element
        target.role = string(current, kAXRoleAttribute)
        target.label = label(of: current)
        target.isSecureField = string(current, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
        guard climb else { return target }
        // A click on the text or icon inside a button presses the button, so judge the button.
        let pressable: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXTab"]
        for _ in 0..<5 where !pressable.contains(target.role ?? "") {
            guard let parent = child(current, kAXParentAttribute), let role = string(parent, kAXRoleAttribute) else { break }
            current = parent
            if pressable.contains(role) {
                target.role = role
                let words = [label(of: parent), target.label].compactMap { $0 }
                target.label = words.isEmpty ? nil : Array(NSOrderedSet(array: words)).compactMap { $0 as? String }.joined(separator: " ")
            }
        }
        return target
    }

    private func label(of element: AXUIElement) -> String? {
        let attributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
        if let text = attributes.lazy.compactMap({ self.string(element, $0) }).first(where: { !$0.isEmpty }) { return String(text.prefix(200)) }
        if let title = child(element, kAXTitleUIElementAttribute), let text = string(title, kAXValueAttribute), !text.isEmpty { return String(text.prefix(200)) }
        // For static text the value is the visible wording. For editable fields it would be private content, so skip those.
        if string(element, kAXRoleAttribute) == (kAXStaticTextRole as String), let text = string(element, kAXValueAttribute), !text.isEmpty {
            return String(text.prefix(200))
        }
        return nil
    }

    private func describe(_ pid: pid_t) -> TargetInfo? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return TargetInfo(appName: app.localizedName ?? "an app", bundleID: app.bundleIdentifier, isSidelight: pid == ownPID)
    }

    private func hit(_ root: AXUIElement, _ p: CGPoint) -> AXUIElement? {
        var out: AXUIElement?
        return AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &out) == .success ? out : nil
    }

    private func topWindowOwner(at p: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        for window in list {
            guard let owner = window[kCGWindowOwnerPID] as? pid_t, owner != ownPID, (window[kCGWindowLayer] as? Int) == 0,
                  let bounds = window[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(p) else { continue }
            return owner
        }
        return nil
    }

    private func pid(_ e: AXUIElement) -> pid_t { var p: pid_t = 0; AXUIElementGetPid(e, &p); return p }

    private func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &out) == .success ? out as? String : nil
    }

    private func child(_ e: AXUIElement, _ attribute: String) -> AXUIElement? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &out) == .success, let out,
              CFGetTypeID(out) == AXUIElementGetTypeID() else { return nil }
        return (out as! AXUIElement)
    }
}

public final class MacAppOpener: AppOpener, Sendable {
    public init() {}

    public func resolve(_ name: String) async -> TargetInfo? {
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == wanted }) {
            return TargetInfo(appName: app.localizedName ?? name, bundleID: app.bundleIdentifier, role: "AXApplication", label: "Open")
        }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        for folder in folders {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where file.lowercased() == wanted + ".app" {
                guard let bundle = Bundle(path: folder + "/" + file), let id = bundle.bundleIdentifier else { continue }
                return TargetInfo(appName: String(file.dropLast(4)), bundleID: id, role: "AXApplication", label: "Open")
            }
        }
        return nil
    }

    public func open(_ app: TargetInfo) async throws {
        guard let id = app.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            throw InputError.failed("\(app.appName) could not be found.")
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
