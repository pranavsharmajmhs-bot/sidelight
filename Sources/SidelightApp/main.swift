import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if let i = CommandLine.arguments.firstIndex(of: "--self-check"), CommandLine.arguments.count > i + 1 {
        SelfCheck.run(into: URL(filePath: CommandLine.arguments[i + 1]))
    } else {
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
