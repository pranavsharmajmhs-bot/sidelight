import Foundation

public enum ScreenAccess: String, Sendable, Codable, CaseIterable { case askEachTask, always, never }

public struct EngineSettings: Sendable, Equatable {
    public var autonomy: AutonomyLevel
    public var screenAccess: ScreenAccess
    public var speakProgress: Bool
    public var runQueueAutomatically: Bool
    public var maxSteps: Int
    public var excludedApps: Set<String>
    public init(autonomy: AutonomyLevel = .askSensitive, screenAccess: ScreenAccess = .askEachTask,
                speakProgress: Bool = true, runQueueAutomatically: Bool = false, maxSteps: Int = 40, excludedApps: Set<String> = []) {
        self.autonomy = autonomy; self.screenAccess = screenAccess; self.speakProgress = speakProgress
        self.runQueueAutomatically = runQueueAutomatically; self.maxSteps = maxSteps
        self.excludedApps = excludedApps
    }
}

public enum Phase: Sendable, Equatable {
    case idle
    case thinking
    case speaking
    case acting(String)
    /// Holding back because the user is using the mouse or keyboard.
    case yielding
    case awaitingApproval
    case paused(PauseReason)
    case failed(Failure)

    /// A task is under way, whether or not it is moving right now.
    public var isTaskActive: Bool {
        switch self {
        case .thinking, .acting, .yielding, .awaitingApproval, .paused: true
        case .idle, .speaking, .failed: false
        }
    }
}

public struct Failure: Sendable, Equatable {
    public let message: String
    public let canRetry: Bool
    public let needsSettings: Bool
}

public enum ApprovalDecision: Sendable, Equatable { case once, forTask, decline }

public struct TranscriptEntry: Sendable, Equatable, Identifiable {
    public enum Role: Sendable, Equatable { case user, assistant, event }
    public let id: UUID
    public let role: Role
    public var text: String
    public init(role: Role, text: String) { id = UUID(); self.role = role; self.text = text }
}

/// One line of the visible record of what was looked at, sent and done. Held in memory only.
public struct ActivityItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case transmitted, controlled, decision, info }
    public let id = UUID()
    public let date = Date()
    public let kind: Kind
    public let text: String
    public init(kind: Kind, text: String) { self.kind = kind; self.text = text }
}

@MainActor public struct EngineDependencies {
    public var capturer: any ScreenCapturer
    public var poster: any EventPoster
    public var inspector: any TargetInspector
    public var apps: any AppOpener
    public var speech: any SpeechOutput
    public var board: AnnotationBoard
    public var presence: any ControlPresence
    public var store: TaskStore
    public var gate: ControlGate
    public var clock: any SessionClock

    public init(capturer: any ScreenCapturer, poster: any EventPoster, inspector: any TargetInspector, apps: any AppOpener,
                speech: any SpeechOutput, board: AnnotationBoard, presence: any ControlPresence, store: TaskStore,
                gate: ControlGate, clock: any SessionClock = SystemClock()) {
        self.capturer = capturer; self.poster = poster; self.inspector = inspector; self.apps = apps
        self.speech = speech; self.board = board; self.presence = presence; self.store = store
        self.gate = gate; self.clock = clock
    }
}
