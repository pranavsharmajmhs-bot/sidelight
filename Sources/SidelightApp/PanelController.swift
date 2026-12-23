import AppKit
import SidelightCore
import SidelightMac
import SwiftUI

/// A floating panel that never activates the app, so the user's own app stays in front and keeps its focus.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// What the panel's view needs to know about its window.
@MainActor @Observable final class PanelPresence {
    var hovering = false
    var isKey = false
    /// Stays open for a moment, so that an answer can be read.
    private(set) var lingering = false
    /// Goes up each time the user asks for the text field.
    private(set) var focusRequests = 0
    @ObservationIgnored private var timer: Task<Void, Never>?

    func linger(_ seconds: Double = 8) {
        lingering = true
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.lingering = false }
        }
    }

    func settle() { timer?.cancel(); lingering = false }
    func requestFocus() { focusRequests += 1 }
}

@MainActor final class PanelController: ControlPresence {
    static let width: CGFloat = 392
    let window: FloatingPanel
    let presence = PanelPresence()
    weak var overlay: AnnotationOverlay?
    private var size = NSSize(width: PanelController.width, height: 54)
    /// Where the running animation ends, or nil when the panel is still.
    private var target: NSRect?
    private var moves = 0
    /// The middle of the top edge, kept while the panel changes size so that it returns to where it was.
    private var anchor: NSPoint?

    init() {
        window = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 54),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.title = "Sidelight"
        window.appearance = NSAppearance(named: .darkAqua)
    }

    func install(_ view: some View) {
        let host = NSHostingView(rootView: view.onPreferenceChange(PanelSize.self) { [weak self] s in
            MainActor.assumeIsolated { self?.resize(s) }
        })
        host.sizingOptions = []
        window.contentView = host
        for (name, isKey) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.presence.isKey = isKey }
            }
        }
        // The user has taken hold of the panel. End any animation, so that it does not pull the other way.
        NotificationCenter.default.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.anchor = nil
                guard let target = self.target else { return }
                self.moves += 1
                self.target = nil
                self.window.setFrame(target, display: true)
            }
        }
        place(on: NSScreen.main ?? NSScreen.screens.first)
    }

    func show(takingFocus: Bool = false) {
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { place(on: NSScreen.main) }
        window.orderFrontRegardless()
        presence.linger()
        if takingFocus { window.makeKey(); presence.requestFocus() }
    }

    func hide() {
        window.orderOut(nil)
        presence.hovering = false
    }

    /// The panel can shrink away from the pointer without any mouse event.
    private func checkHover() {
        if !window.frame.contains(NSEvent.mouseLocation) { presence.hovering = false }
    }

    private func place(on screen: NSScreen?) {
        guard let area = screen?.visibleFrame else { return }
        anchor = nil
        window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 8, width: size.width, height: size.height), display: true)
    }

    /// Grows downwards and to both sides, and stays on screen.
    private func resize(_ new: CGSize) {
        guard new.width > 0, new.height > 0, abs(new.height - size.height) > 0.5 || abs(new.width - size.width) > 0.5 else { return }
        size = new
        var frame = target ?? window.frame
        let top = anchor ?? NSPoint(x: frame.midX, y: frame.maxY)
        anchor = top
        frame = NSRect(x: top.x - new.width / 2, y: top.y - new.height, width: new.width, height: new.height)
        if let area = window.screen?.visibleFrame, !area.contains(frame) {
            frame.origin.x = max(area.minX, min(frame.minX, area.maxX - frame.width))
            frame.origin.y = max(area.minY, min(frame.minY, area.maxY - frame.height))
        }
        move(to: frame, over: 0.26)
    }

    private func move(to frame: NSRect, over seconds: Double) {
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            target = nil
            window.setFrame(frame, display: true)
            window.invalidateShadow()
            checkHover()
            return
        }
        moves += 1
        let move = moves
        target = frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            window.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, move == self.moves else { return }
                self.target = nil
                self.window.invalidateShadow()
                self.checkHover()
            }
        })
    }

    // MARK: ControlPresence

    func makeWay(for point: CGPoint?) async {
        var moved = false
        if window.isKeyWindow {
            // Ordering a non-activating panel out and back returns the keyboard to the app the user was in.
            window.orderOut(nil)
            window.orderFrontRegardless()
            moved = true
        }
        if let point {
            if covers(target ?? window.frame, point) {
                dodge(point)
                moved = true
                try? await Task.sleep(for: .milliseconds(200))
            } else if target != nil, covers(window.frame, point) {
                // It is already on its way out.
                moved = true
                try? await Task.sleep(for: .milliseconds(280))
            }
        }
        // The window server needs a moment before events and lookups see the new arrangement.
        if moved { try? await Task.sleep(for: .milliseconds(80)) }
    }

    private func covers(_ frame: NSRect, _ point: CGPoint) -> Bool { ScreenSpace.global(frame).insetBy(dx: -24, dy: -24).contains(point) }

    private func dodge(_ point: CGPoint) {
        guard let area = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = (target ?? window.frame).size
        let corners = [area.maxX - size.width - 16, area.minX + 16].flatMap { x in
            [area.maxY - size.height - 16, area.minY + 16].map { NSRect(origin: NSPoint(x: x, y: $0), size: size) }
        }
        if let free = corners.first(where: { !covers($0, point) }) {
            anchor = nil
            move(to: free, over: 0.18)
        }
    }

    func showPointer(at point: CGPoint?, on display: DisplayInfo?) { overlay?.showPointer(at: point, on: display?.id) }
}

struct PanelSize: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Reports whether the mouse is over the view, also while another app is in front.
struct HoverReader: NSViewRepresentable {
    let report: (Bool) -> Void

    final class Area: NSView {
        var report: ((Bool) -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { report?(true) }
        override func mouseExited(with event: NSEvent) { report?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Area { let v = Area(); v.report = report; return v }
    func updateNSView(_ view: Area, context: Context) { view.report = report }
}
