import CoreGraphics
import Foundation

// The seams between layers. The core depends only on these; SidelightMac provides the real versions and
// SidelightFakes the simulated ones.

// MARK: Time

public protocol SessionClock: Sendable {
    func sleep(_ seconds: Double) async throws
}

public struct SystemClock: SessionClock {
    public init() {}
    public func sleep(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
}

// MARK: Capture

public struct Screenshot: Sendable, Equatable {
    public let image: ImageData
    public let size: PixelSize
    public let display: DisplayInfo
    public init(image: ImageData, size: PixelSize, display: DisplayInfo) {
        self.image = image; self.size = size; self.display = display
    }
}

public enum CaptureError: Error, Sendable, Equatable, LocalizedError {
    case notPermitted, displayMissing, failed(String)
    public var errorDescription: String? {
        switch self {
        case .notPermitted: "Screen Recording permission is off. The user can turn it on in System Settings > Privacy & Security."
        case .displayMissing: "That display is no longer connected."
        case .failed(let m): "The screen could not be captured. \(m)"
        }
    }
}

public protocol ScreenCapturer: Sendable {
    func displays() async -> [DisplayInfo]
    /// Captures one display, or one region of it in global points, sized for the model.
    func capture(_ display: DisplayInfo, region: CGRect?) async throws -> Screenshot
}

// MARK: Input

public enum InputEvent: Sendable, Equatable {
    case move(CGPoint)
    case button(MouseButton, down: Bool, at: CGPoint, clickCount: Int, KeyModifiers)
    case drag(MouseButton, to: CGPoint)
    case scroll(ScrollDirection, lines: Int, at: CGPoint, KeyModifiers)
    case key(KeyChord, down: Bool)
    case text(String)
}

public enum InputError: Error, Sendable, Equatable, LocalizedError {
    case notPermitted, failed(String)
    public var errorDescription: String? {
        switch self {
        case .notPermitted: "Accessibility permission is off. The user can turn it on in System Settings > Privacy & Security."
        case .failed(let m): m
        }
    }
}

/// Sends one low-level event. Implementations must return quickly: they are called with the control gate held.
public protocol EventPoster: Sendable {
    var isPermitted: Bool { get }
    var pointer: CGPoint { get }
    func post(_ event: InputEvent) throws
}

public protocol AppOpener: Sendable {
    /// Finds an installed app without opening it.
    func resolve(_ name: String) async -> TargetInfo?
    func open(_ app: TargetInfo) async throws
}

// MARK: Inspection

/// What the accessibility tree says about the control that is about to receive input.
public struct TargetInfo: Sendable, Equatable {
    public var appName: String
    public var bundleID: String?
    public var role: String?
    public var label: String?
    public var isSecureField: Bool
    public var isSidelight: Bool
    /// The button that Return would press in the focused window, if the app reports one.
    public var defaultButton: String?

    public init(appName: String, bundleID: String? = nil, role: String? = nil, label: String? = nil,
                isSecureField: Bool = false, isSidelight: Bool = false, defaultButton: String? = nil) {
        self.appName = appName; self.bundleID = bundleID; self.role = role; self.label = label
        self.isSecureField = isSecureField; self.isSidelight = isSidelight; self.defaultButton = defaultButton
    }

    public var appKey: String { bundleID ?? appName }
}

public protocol TargetInspector: Sendable {
    func target(at point: CGPoint) async -> TargetInfo?
    func focused() async -> TargetInfo?
}

// MARK: Speech

public enum SpeechEvent: Sendable, Equatable {
    case partial(String)
    case level(Double)
}

public enum SpeechError: Error, Sendable, Equatable, LocalizedError {
    case notPermitted(String), unavailable(String)
    public var errorDescription: String? {
        switch self { case .notPermitted(let m), .unavailable(let m): m }
    }
}

@MainActor public protocol SpeechInput: AnyObject {
    /// Starts the microphone. Each `partial` carries the whole utterance heard so far.
    func start() async throws -> AsyncThrowingStream<SpeechEvent, any Error>
    func stop()
}

@MainActor public protocol SpeechOutput: AnyObject {
    var isSpeaking: Bool { get }
    func enqueue(_ sentence: String)
    /// Silences speech at once and drops anything queued.
    func stop()
}

// MARK: Presentation

/// The parts of the interface that the engine has to coordinate with while it drives.
@MainActor public protocol ControlPresence: AnyObject {
    /// Hand keyboard focus back to the user's app and move the panel off `point`, so input lands where intended.
    func makeWay(for point: CGPoint?) async
    func showPointer(at point: CGPoint?, on display: DisplayInfo?)
}

@MainActor public protocol AnnotationSurface: AnyObject {
    func render(_ annotations: [Annotation])
}
