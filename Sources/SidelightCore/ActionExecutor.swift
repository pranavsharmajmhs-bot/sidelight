import CoreGraphics
import Foundation

/// Turns one control action into low-level events. Each event passes the gate on its own, so a pause, a stop or the
/// user's own hand takes effect between two mouse steps or two typed characters.
public struct ActionExecutor: Sendable {
    public struct Interrupted: Error, Sendable, Equatable {
        public let cause: GateError
        /// What had already happened, in words the model can use to re-plan.
        public let progress: String
    }

    let poster: any EventPoster
    let gate: ControlGate
    let clock: any SessionClock

    public init(poster: any EventPoster, gate: ControlGate, clock: any SessionClock) {
        self.poster = poster; self.gate = gate; self.clock = clock
    }

    /// `action` must already be in global points.
    public func run(_ action: AssistantAction, permit: ControlGate.Permit) async throws {
        guard poster.isPermitted else { throw InputError.notPermitted }
        gate.enterControl()
        defer { gate.leaveControl() }
        var progress = "Nothing had been sent yet."
        do {
            switch action {
            case .click(let button, let count, let point, let modifiers):
                let target = point ?? poster.pointer
                try await glide(to: target, permit)
                for n in 1...max(count, 1) {
                    try await press(button, at: target, clickCount: n, modifiers, permit)
                    progress = "\(n) of \(count) clicks had been sent."
                }
            case .drag(let from, let to, let modifiers):
                try await glide(to: from, permit)
                try await drag(from: from, to: to, modifiers, permit)
            case .move(let point): try await glide(to: point, permit)
            case .scroll(let direction, let amount, let point, let modifiers):
                let target = point ?? poster.pointer
                if point != nil { try await glide(to: target, permit) }
                for n in 1...max(amount, 1) {
                    try send(.scroll(direction, lines: 1, at: target, modifiers), permit)
                    progress = "\(n) of \(amount) scroll steps had been sent."
                    try await clock.sleep(0.012)
                }
            case .type(let text):
                var sent = 0
                for character in text {
                    try await typeOne(character, permit)
                    sent += 1
                    progress = "\(sent) of \(text.count) characters had been typed."
                    try await clock.sleep(0.008)
                }
            case .key(let chord, let times):
                for n in 1...max(times, 1) {
                    try await tap(chord, permit)
                    progress = "\(n) of \(times) key presses had been sent."
                }
            default: return
            }
        } catch let cause as GateError {
            throw Interrupted(cause: cause, progress: progress)
        } catch is CancellationError {
            throw Interrupted(cause: .stopped, progress: progress)
        }
    }

    private func send(_ event: InputEvent, _ permit: ControlGate.Permit) throws {
        try gate.perform(permit) { try poster.post(event) }
    }

    /// Moves in visible steps, so the user can see where the pointer is going and can object.
    private func glide(to end: CGPoint, _ permit: ControlGate.Permit) async throws {
        let start = poster.pointer
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(1, min(18, Int(distance / 30)))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            try send(.move(CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)), permit)
            try await clock.sleep(0.012)
        }
    }

    private func press(_ button: MouseButton, at point: CGPoint, clickCount: Int, _ modifiers: KeyModifiers,
                       _ permit: ControlGate.Permit) async throws {
        try send(.button(button, down: true, at: point, clickCount: clickCount, modifiers), permit)
        // A held button is always released, even if the assistant was interrupted while it was down.
        defer { try? poster.post(.button(button, down: false, at: point, clickCount: clickCount, modifiers)) }
        try await clock.sleep(0.03)
    }

    private func drag(from: CGPoint, to: CGPoint, _ modifiers: KeyModifiers, _ permit: ControlGate.Permit) async throws {
        try send(.button(.left, down: true, at: from, clickCount: 1, modifiers), permit)
        var position = from
        defer { try? poster.post(.button(.left, down: false, at: position, clickCount: 1, modifiers)) }
        try await clock.sleep(0.08)
        for i in 1...20 {
            let t = Double(i) / 20
            let next = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            try send(.drag(.left, to: next), permit)
            position = next
            try await clock.sleep(0.015)
        }
        try await clock.sleep(0.05)
    }

    private func tap(_ chord: KeyChord, _ permit: ControlGate.Permit) async throws {
        try send(.key(chord, down: true), permit)
        defer { try? poster.post(.key(chord, down: false)) }
        try await clock.sleep(0.02)
    }

    private func typeOne(_ character: Character, _ permit: ControlGate.Permit) async throws {
        switch character {
        case "\n", "\r", "\r\n": try await tap(KeyChord(.named(.return)), permit)
        case "\t": try await tap(KeyChord(.named(.tab)), permit)
        default: try send(.text(String(character)), permit)
        }
    }
}
