import Foundation

public enum PauseReason: Sendable, Equatable {
    case userRequested
    case userTookOver
}

public enum UserInputKind: Sendable, Equatable {
    case pointer(distance: Double)
    case click, key, scroll
}

public enum GateError: Error, Sendable, Equatable { case paused(PauseReason), stopped }

/// The single switch between "the user is in control" and "the assistant may act".
///
/// Every input event the assistant sends goes through `perform`, which checks the switch and posts the event under
/// one lock. `pause`, `stop` and `noteUserInput` take the same lock and may be called from any thread, so once one of
/// them returns, no further event can be sent. Nothing here waits for the main thread or for the model.
public final class ControlGate: @unchecked Sendable {
    public enum State: Sendable, Equatable { case idle, running, paused(PauseReason) }
    public struct Permit: Sendable, Equatable { fileprivate let epoch: Int }

    /// Pointer travel, in points, that counts as taking over. Smaller bumps of the desk are ignored.
    public static let takeoverDistance = 14.0
    private static let travelWindow = 0.35

    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private var state: State = .idle
    private var epoch = 0
    private var controlDepth = 0
    private var travel = 0.0
    private var travelStart = -Double.infinity
    private var lastInput = -Double.infinity
    private var inputSerial = 0
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var observer: (@Sendable (State) -> Void)?

    public init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    /// Called after each state change, on whichever thread caused it and outside the lock.
    public func onChange(_ handler: @escaping @Sendable (State) -> Void) { lock.withLock { observer = handler } }

    public var current: State { lock.withLock { state } }
    /// Rises with each click, key press or scroll by the user. A screenshot older than the latest one is out of date.
    public var userInputSerial: Int { lock.withLock { inputSerial } }
    public var secondsSinceUserInput: Double { lock.withLock { now() - lastInput } }

    public func begin() -> Permit {
        let permit = lock.withLock { () -> Permit in
            epoch += 1
            state = .running
            travel = 0
            return Permit(epoch: epoch)
        }
        notify(.running)
        return permit
    }

    public func pause(_ reason: PauseReason) {
        let changed = lock.withLock { () -> Bool in
            guard state == .running else { return false }
            state = .paused(reason)
            return true
        }
        if changed { notify(.paused(reason)) }
    }

    public func resume() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, any Error>]? in
            guard case .paused = state else { return nil }
            state = .running
            travel = 0
            lastInput = -.infinity
            defer { waiters.removeAll() }
            return Array(waiters.values)
        }
        guard let ready else { return }
        ready.forEach { $0.resume() }
        notify(.running)
    }

    /// Invalidates every permit handed out so far.
    public func stop() {
        let (ready, changed) = lock.withLock { () -> ([CheckedContinuation<Void, any Error>], Bool) in
            let changed = state != .idle
            epoch += 1
            state = .idle
            defer { waiters.removeAll() }
            return (Array(waiters.values), changed)
        }
        ready.forEach { $0.resume(throwing: GateError.stopped) }
        if changed { notify(.idle) }
    }

    /// Runs `body` only while `permit` is valid and nothing has paused the assistant.
    public func perform<T>(_ permit: Permit, _ body: () throws -> T) throws -> T {
        try lock.withLock {
            try check(permit)
            return try body()
        }
    }

    public func requireRunning(_ permit: Permit) throws { try lock.withLock { try check(permit) } }

    private func check(_ permit: Permit) throws {
        guard permit.epoch == epoch else { throw GateError.stopped }
        switch state {
        case .running: return
        case .paused(let reason): throw GateError.paused(reason)
        case .idle: throw GateError.stopped
        }
    }

    public func waitUntilRunning(_ permit: Permit) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let immediate: Result<Void, any Error>? = lock.withLock {
                    if Task.isCancelled || permit.epoch != epoch { return .failure(GateError.stopped) }
                    if state == .running { return .success(()) }
                    waiters[id] = c
                    return nil
                }
                if let immediate { c.resume(with: immediate) }
            }
        } onCancel: {
            let waiter = lock.withLock { waiters.removeValue(forKey: id) }
            waiter?.resume(throwing: GateError.stopped)
        }
    }

    /// Marks the span in which the assistant is driving. User input inside it takes over at once.
    public func enterControl() { lock.withLock { controlDepth += 1; travel = 0 } }
    public func leaveControl() { lock.withLock { controlDepth = max(0, controlDepth - 1) } }

    /// Reports input that came from the user's own devices.
    public func noteUserInput(_ kind: UserInputKind) {
        let tookOver = lock.withLock { () -> Bool in
            let time = now()
            var deliberate = true
            if case .pointer(let distance) = kind {
                if time - travelStart > Self.travelWindow { travel = 0; travelStart = time }
                travel += distance
                deliberate = travel >= Self.takeoverDistance
            } else {
                inputSerial += 1
            }
            guard deliberate else { return false }
            lastInput = time
            guard controlDepth > 0, state == .running else { return false }
            state = .paused(.userTookOver)
            return true
        }
        if tookOver { notify(.paused(.userTookOver)) }
    }

    private func notify(_ state: State) { lock.withLock { observer }?(state) }
}
