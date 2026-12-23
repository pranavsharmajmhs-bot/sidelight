import AppKit
import SidelightCore
import SidelightMac
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var hotKeys: HotKeys!
    private var statusItem: NSStatusItem!
    private var windows: [String: NSWindow] = [:]
    private var localMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let folder = URL.applicationSupportDirectory.appending(path: "Sidelight")
        model = AppModel(preferences: Preferences(), store: TaskStore(file: folder.appending(path: "tasks-and-notes.json")))
        model.openSettings = { [weak self] in self?.showSettings() }
        model.openPractice = { [weak self] in self?.showPractice() }
        model.panel.install(PanelView(model: model))

        hotKeys = HotKeys { [weak self] action in self?.handle(action) }
        model.takenShortcuts = hotKeys.unavailable
        NSApp.mainMenu = Self.editMenu()
        setUpStatusItem()
        watchOwnWindows()
        pauseWhenAway()
        // Only events already meant for Sidelight's own windows. Used to notice a takeover in the practice window.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel, .keyDown, .mouseMoved]) { [weak self] event in
            guard let self, let practice = self.windows["practice"], event.window === practice else { return event }
            switch event.type {
            case .leftMouseDown: self.model.noteDemoInput(.click)
            case .scrollWheel: self.model.noteDemoInput(.scroll)
            case .keyDown: self.model.noteDemoInput(.key)
            default: self.model.noteDemoInput(.pointer(distance: hypot(event.deltaX, event.deltaY)))
            }
            return event
        }
        if model.preferences.onboarded { showPanelOrMissingSetup() } else { showOnboarding() }
    }

    func applicationWillTerminate(_ notification: Notification) { model?.stop() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showPanelOrMissingSetup(); return false }

    /// Without a key or an address nothing works yet, so opening the app leads to where that is entered.
    private func showPanelOrMissingSetup() {
        model.panel.show()
        if model.missing != nil { showSettings() }
    }

    private func handle(_ action: HotKeys.Action) {
        switch action {
        case .talk: model.panel.show(); model.toggleVoice()
        case .stop: model.stop()
        case .pause: model.togglePause()
        case .approve: model.engine.resolveApproval(.once)
        }
    }

    /// Nothing goes on while nobody can see it: locking, sleeping or switching user pauses the task and closes the microphone.
    private func pauseWhenAway() {
        let away: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.voice.cancel()
                if self?.model.engine.phase.isTaskActive == true { self?.model.engine.pause() }
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main, using: away)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: away)
    }

    // MARK: Menus

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon()
    }

    /// Redraws whenever the phase changes, so control is visible even when the panel is hidden.
    private func updateStatusIcon() {
        withObservationTracking {
            let phase = model.engine.phase
            // A question or a failure must not go unseen because the panel is hidden.
            switch phase {
            case .awaitingApproval, .failed: if !model.panel.window.isVisible { model.panel.show() }
            default: break
            }
            let color = NSColor(Lamp.color(phase))
            let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
                NSColor.labelColor.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5))
                ring.lineWidth = 1.5
                ring.stroke()
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 5.5, dy: 5.5)).fill()
                return true
            }
            image.accessibilityDescription = "Sidelight: \(Lamp.title(phase))"
            statusItem.button?.image = image
        } onChange: { [weak self] in Task { @MainActor in self?.updateStatusIcon() } }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: Lamp.title(model.engine.phase), action: nil, keyEquivalent: "")
        menu.addItem(status)
        menu.addItem(.separator())
        func add(_ title: String, _ action: Selector) { let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self; menu.addItem(i) }
        if model.engine.phase.isTaskActive {
            if case .paused = model.engine.phase { add("Resume", #selector(togglePause)) } else { add("Pause", #selector(togglePause)) }
            add("Stop", #selector(stop))
            menu.addItem(.separator())
        }
        add("Show Panel", #selector(showPanel))
        add("Run the Demo", #selector(runDemo))
        add("Welcome Guide", #selector(showOnboarding))
        add("Settings…", #selector(showSettings))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Sidelight", action: #selector(NSApplication.terminate), keyEquivalent: ""))
    }

    /// Without a main menu, copy and paste do not work in text fields.
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        edit.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w"))
        let main = NSMenu(), app = NSMenuItem(), item = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(NSMenuItem(title: "Quit Sidelight", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        item.submenu = edit
        main.items = [app, item]
        return main
    }

    @objc private func togglePause() { model.togglePause() }
    @objc private func stop() { model.stop() }
    @objc private func showPanel() { model.panel.show(takingFocus: true) }
    @objc private func runDemo() { model.panel.show(); model.runDemo() }

    // MARK: Windows

    @objc private func showSettings() { present("settings", "Sidelight Settings") { SettingsView(model: model) } }

    @objc private func showOnboarding() {
        present("welcome", "Welcome to Sidelight") {
            OnboardingView(model: model) { [weak self] demo in
                guard let self else { return }
                self.model.preferences.onboarded = true
                self.windows.removeValue(forKey: "welcome")?.close()
                self.model.panel.show()
                if demo { self.model.runDemo() }
            }
        }
    }

    private func showPractice() {
        guard windows["practice"]?.isVisible != true else { return }
        present("practice", "Practice") { PracticeView(desk: model.desk) }
        windows["practice"]?.acceptsMouseMovedEvents = true
        // Lay out now: the demo needs to know where the controls are.
        windows["practice"]?.contentView?.layoutSubtreeIfNeeded()
    }

    private func present(_ id: String, _ title: String, @ViewBuilder content: () -> some View) {
        if windows[id] == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.title = title
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            if id == "welcome" {
                window.appearance = NSAppearance(named: .darkAqua)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.backgroundColor = NSColor(Theme.night)
            }
            window.center()
            windows[id] = window
        }
        NSApp.activate(ignoringOtherApps: true)
        windows[id]?.makeKeyAndOrderFront(nil)
    }

    /// Tells the input monitor and the inspector where Sidelight's own windows are.
    private func watchOwnWindows() {
        let names: [Notification.Name] = [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                                          NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportOwnWindows() }
            }
        }
        reportOwnWindows()
    }

    private func reportOwnWindows() {
        let own = NSApp.windows.filter { $0.isVisible && !$0.ignoresMouseEvents && $0 !== windows["practice"] && $0.level.rawValue < NSWindow.Level.statusBar.rawValue }
        model.updateOwnInterface(frames: own.map { ScreenSpace.global($0.frame) }, hasFocus: own.contains(where: \.isKeyWindow))
    }
}
