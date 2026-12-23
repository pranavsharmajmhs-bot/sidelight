import AppKit
import SidelightCore
import SidelightMac
import SwiftUI

/// `Sidelight --self-check <folder>` plays the demo through the real engine and interface, answers its questions,
/// interrupts it once, and saves pictures of each state. It uses no permission, account or saved setting.
@MainActor enum SelfCheck {
    static func run(into folder: URL) {
        let suite = "org.sidelight.selfcheck"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let preferences = Preferences(defaults)
        preferences.muted = true
        preferences.provider = .demo
        let model = AppModel(preferences: preferences, store: TaskStore(file: nil))
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await play(model, folder)
                print("Self-check passed.")
                defaults.removePersistentDomain(forName: suite)
                exit(0)
            } catch {
                print("Self-check failed: \(error)")
                for item in model.engine.activity { print("  \(item.text)") }
                exit(1)
            }
        }
        NSApp.run()
    }

    private struct Problem: Error, CustomStringConvertible { let description: String }

    private static func wait(_ what: String, seconds: Double = 25, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { throw Problem(description: "timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private static func play(_ model: AppModel, _ folder: URL) async throws {
        let practice = NSWindow(contentViewController: NSHostingController(rootView: PracticeView(desk: model.desk)))
        practice.title = "Practice"
        practice.styleMask = [.titled]
        practice.center()
        practice.orderFrontRegardless()
        model.panel.install(PanelView(model: model, pinned: true))
        model.panel.show()
        try await wait("the practice window") { model.desk.frames.count == 3 }

        func shoot(_ name: String) throws { try picture(model.panel.window.contentView!, folder, name) }
        try shoot("01-ready")
        model.store.addTask("Tidy the Downloads folder")
        model.store.addNote("Prefers metric units", byAssistant: true)

        model.send("Show me what you can do")
        try await wait("the first action") { if case .acting = model.engine.phase { true } else { false } }
        try await Task.sleep(for: .milliseconds(900))
        try picture(practice.contentView!, folder, "02-practice")
        model.panel.presence.settle()
        try await still(PanelView(model: model), folder, "02-small")
        for window in NSApp.windows where window.ignoresMouseEvents && window.isVisible { try picture(window.contentView!, folder, "03-drawings") }

        try await wait("a question about the app") { model.engine.pendingApproval != nil }
        try await Task.sleep(for: .milliseconds(150))
        try shoot("04-question")
        model.engine.resolveApproval(.forTask)

        try await wait("typing to start") { !model.desk.draft.isEmpty }
        model.noteDemoInput(.click)
        try await wait("the takeover") { model.engine.phase == .paused(.userTookOver) }
        let typed = model.desk.draft
        try await Task.sleep(for: .milliseconds(500))
        guard model.desk.draft == typed else { throw Problem(description: "typing went on after a takeover") }
        guard typed != DemoModel.item else { throw Problem(description: "the takeover came too late to interrupt typing") }
        try shoot("05-taken-over")
        model.togglePause()

        try await wait("the sensitive question") { model.engine.pendingApproval?.title.contains("Share list") == true }
        guard model.desk.items.contains(DemoModel.item), !model.desk.shared else { throw Problem(description: "wrong state before sharing: \(model.desk.items)") }
        try await Task.sleep(for: .milliseconds(150))
        try shoot("06-sensitive")
        model.engine.resolveApproval(.once)
        try await wait("the end") { model.engine.phase == .idle }
        guard model.desk.shared else { throw Problem(description: "sharing did not happen after approval") }
        for window in NSApp.windows where window.ignoresMouseEvents && window.isVisible { try picture(window.contentView!, folder, "07-stroke") }
        try shoot("08-finished")

        for drawer in PanelView.Drawer.allCases {
            try await still(PanelView(model: model, drawer: drawer), folder, "09-\(drawer.rawValue.lowercased())")
        }
        for step in 0...3 { try await still(OnboardingView(model: model, step: step) { _ in }, folder, "10-welcome-\(step + 1)") }
        for (tab, name) in [(SettingsView.Tab.model, "model"), (.voice, "voice"), (.control, "control"), (.privacy, "privacy")] {
            try await still(SettingsView(model: model, tab: tab), folder, "11-settings-\(name)")
        }
        for provider in [ProviderKind.free, .cloudflare, .gemini, .anthropic, .compatible] {
            model.preferences.provider = provider
            try await still(SettingsView(model: model, tab: .model), folder, "12-model-\(provider.rawValue)")
        }
    }

    private static func still(_ view: some View, _ folder: URL, _ name: String) async throws {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled]
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(350))
        try picture(window.contentView!, folder, name)
        window.close()
    }

    /// Draws a view of our own into a file. This is not a screen capture and needs no permission.
    private static func picture(_ view: NSView, _ folder: URL, _ name: String) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Problem(description: "no bitmap for \(name)") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    }
}
