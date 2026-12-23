import AppKit
import ApplicationServices
import AVFoundation
import Speech

public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case microphone, speech, screen, accessibility
    public enum Status: Sendable { case granted, notAsked, off }
    public var id: String { rawValue }

    public var status: Status {
        switch self {
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .off
            }
        case .speech:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .off
            }
        // macOS does not say whether these two were ever asked for, only whether they are on.
        case .screen: CGPreflightScreenCaptureAccess() ? .granted : .off
        case .accessibility: AXIsProcessTrusted() ? .granted : .off
        }
    }

    /// Shows the system's own prompt. Only called when the user presses a button that says so.
    @MainActor public func request() async {
        switch self {
        case .microphone:
            if status == .off { openSettings() } else { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        case .speech:
            if status == .off { openSettings() } else {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    SFSpeechRecognizer.requestAuthorization { @Sendable _ in c.resume() }
                }
            }
        case .screen:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .accessibility:
            // The value of kAXTrustedCheckOptionPrompt, which is not concurrency-safe to read as a global.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    @MainActor public func openSettings() {
        let pane = switch self {
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .screen: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
