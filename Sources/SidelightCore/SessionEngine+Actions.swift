import CoreGraphics
import Foundation

extension SessionEngine {
    private enum Halt {
        static let failed = "Not executed: an earlier computer action in this turn failed."
        static let interrupted = "Not executed: the user interrupted."
        static let newWords = "Not executed: the user said something new. Read their message first."
    }

    private struct Refusal: Error { let message: String; var interrupted = false }

    /// Runs calls in order and answers every one of them, because providers reject a history with unanswered calls.
    /// After the first failure or interruption the rest are skipped: they were planned for a screen that never came about.
    func execute(_ calls: [ToolCall], _ permit: ControlGate.Permit) async -> [ToolResult] {
        var results: [ToolResult] = []
        var halted: String?
        var controlled = false, sawResult = false
        for call in calls {
            if halted == nil, !interjections.isEmpty { halted = Halt.newWords }
            if let halted {
                results.append(ToolResult(call: call, text: halted, isError: true))
                continue
            }
            do {
                guard var input = call.input else { throw ActionParseError(message: "The arguments were not valid JSON.") }
                if let grid = model.positionGrid, let image = observation?.mapper.image {
                    input = PositionGrid.pixels(input, grid: grid, width: image.width, height: image.height)
                }
                let action = try ActionParser.parse(name: call.name, input: input)
                try deps.gate.requireRunning(permit)
                phase = .acting(action.summary)
                let result = try await perform(action, call: call, permit)
                controlled = controlled || action.takesControl
                if case .screenshot = action { sawResult = true } else if action.takesControl { sawResult = false }
                results.append(result)
            } catch let refusal as Refusal {
                results.append(ToolResult(call: call, text: refusal.message, isError: true))
                halted = refusal.interrupted ? Halt.interrupted : Halt.failed
            } catch is GateError {
                results.append(ToolResult(call: call, text: Halt.interrupted, isError: true))
                halted = Halt.interrupted
            } catch {
                log(.info, "\(call.name) did not work: \(error.localizedDescription)")
                results.append(ToolResult(call: call, text: error.localizedDescription, isError: true))
                halted = Halt.failed
            }
        }
        // Showing the outcome right away saves the model a round trip.
        if controlled, !sawResult, halted != Halt.interrupted, halted != Halt.newWords, let last = results.indices.last {
            try? await deps.clock.sleep(0.35)
            if (try? deps.gate.requireRunning(permit)) != nil, let shot = try? await look(permit) {
                results[last].images.append(shot.image)
                results[last].text += (results[last].text.isEmpty ? "" : "\n") + "The screen now is attached."
            }
        }
        return results
    }

    private func perform(_ action: AssistantAction, call: ToolCall, _ permit: ControlGate.Permit) async throws -> ToolResult {
        func ok(_ text: String = "OK", _ images: [ImageData] = []) -> ToolResult { ToolResult(call: call, text: text, images: images) }

        switch action {
        case .screenshot:
            let shot = try await look(permit)
            return ok(await describe(shot), [shot.image])
        case .zoom(let region):
            let global = try mapped(region)
            guard let display = observation?.mapper.display else { throw needLook }
            try await requireScreenConsent()
            let shot = try await deps.capturer.capture(display, region: global)
            try deps.gate.requireRunning(permit)
            log(.transmitted, "Sent a close-up of \(display.name) to \(model.destination)")
            return ok("Close-up of the region. Coordinates still refer to the full screenshot.", [shot.image])
        case .cursorPosition:
            guard let mapper = observation?.mapper else { throw needLook }
            let p = mapper.toImage(deps.poster.pointer)
            return ok("[\(Int(p.x)), \(Int(p.y))]")
        case .wait(let seconds):
            do { try await deps.clock.sleep(seconds) } catch { throw GateError.stopped }
            return ok()
        case .switchDisplay(let id):
            let displays = await deps.capturer.displays()
            guard let display = displays.first(where: { $0.id == id }) else {
                throw Refusal(message: "There is no display \(id). Available: \(list(displays)).")
            }
            activeDisplay = display
            observation = nil
            return ok("Now using \(display.name). Take a screenshot before using coordinates.")

        case .drawLabel(let point, let text, let color):
            return ok(try draw(.label(mapped(point), text), color))
        case .drawStroke(let points, let color):
            return ok(try draw(.stroke(points.map { try mapped($0) }), color))
        case .drawBox(let rect, let color):
            return ok(try draw(.box(mapped(rect)), color))
        case .erase(let target):
            var global = target
            if case .region(let r) = target { global = .region(try mapped(r)) }
            return ok("Erased \(deps.board.erase(global, displayID: activeDisplay?.id)) drawing(s).")

        case .saveNote(let text):
            deps.store.addNote(text, byAssistant: true)
            log(.info, "Saved a note: \(text.prefix(80))")
            return ok()
        case .queueTask(let title):
            deps.store.addTask(title)
            return ok("Added to the queue. It will not start until the user runs it.")
        case .finishTask(let outcome, let summary):
            // Outside the queue there is nothing to report on.
            if queuedTask != nil { queuedOutcome = (outcome, summary) }
            return ok()
        case .requestApproval(let summary):
            let decision = await ask(Confirmation(title: "Go ahead with this step?", detail: summary))
            try deps.gate.requireRunning(permit)
            guard decision != .decline else { throw Refusal(message: "The user declined: \(summary)") }
            return ok("Approved.")

        case .click, .drag, .move, .scroll, .type, .key, .openApp:
            try await control(toGlobal(action), permit)
            return ok()
        }
    }

    // MARK: Looking

    @discardableResult private func look(_ permit: ControlGate.Permit) async throws -> Screenshot {
        try await requireScreenConsent()
        try deps.gate.requireRunning(permit)
        let displays = await deps.capturer.displays()
        guard let display = displays.first(where: { $0.id == activeDisplay?.id }) ?? displays.first(where: \.isMain) ?? displays.first else {
            throw CaptureError.displayMissing
        }
        activeDisplay = display
        let serial = deps.gate.userInputSerial
        let shot = try await deps.capturer.capture(display, region: nil)
        try deps.gate.requireRunning(permit)
        observation = Sighting(mapper: CoordinateMapper(image: shot.size, display: display), inputSerial: serial)
        log(.transmitted, "Sent a picture of \(display.name) to \(model.destination)")
        return shot
    }

    private func requireScreenConsent() async throws {
        switch settings.screenAccess {
        case .never: throw Refusal(message: "The user has turned screen sharing off. Work without seeing the screen.")
        case .always: return
        case .askEachTask:
            if model.isLocal || grants.contains("screen") { return }
            let decision = await ask(Confirmation(title: "Share your screen for this task?",
                                                  detail: "Pictures of the display go to \(model.destination). Apps you excluded in Settings are left out."
                                                      + (model.dataWarning.map { " " + $0 } ?? ""),
                                                  grantKey: "screen"))
            guard decision != .decline else { throw Refusal(message: "The user declined to share the screen.") }
            grants.insert("screen")
        }
    }

    private func describe(_ shot: Screenshot) async -> String {
        let displays = await deps.capturer.displays()
        let base = model.positionGrid == nil ? "\(shot.display.name), \(shot.size.width) by \(shot.size.height) pixels." : "\(shot.display.name)."
        return displays.count > 1 ? base + " All displays: \(list(displays))." : base
    }

    private func list(_ displays: [DisplayInfo]) -> String { displays.map { "\($0.id) = \($0.name)" }.joined(separator: ", ") }

    // MARK: Coordinates

    private var needLook: Refusal { Refusal(message: "Take a screenshot first: there is no current one to refer to.") }

    private func mapped(_ p: CGPoint) throws -> CGPoint {
        guard let mapper = observation?.mapper else { throw needLook }
        guard let global = mapper.toGlobal(p) else {
            throw Refusal(message: "(\(Int(p.x)), \(Int(p.y))) is outside the \(mapper.image.width) by \(mapper.image.height) screenshot.")
        }
        return global
    }

    private func mapped(_ r: CGRect) throws -> CGRect {
        let a = try mapped(r.origin), b = try mapped(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func toGlobal(_ action: AssistantAction) throws -> AssistantAction {
        switch action {
        case .click(let b, let n, let p, let m): .click(b, count: n, at: try p.map(mapped), m)
        case .drag(let a, let b, let m): .drag(from: try mapped(a), to: try mapped(b), m)
        case .move(let p): .move(try mapped(p))
        case .scroll(let d, let n, let p, let m): .scroll(d, amount: n, at: try p.map(mapped), m)
        default: action
        }
    }

    private func draw(_ shape: Annotation.Shape, _ color: InkColor) throws -> String {
        guard let display = observation?.mapper.display else { throw needLook }
        return "Drawn with id \(deps.board.add(shape, color: color, displayID: display.id))."
    }

    // MARK: Control

    private func control(_ action: AssistantAction, _ permit: ControlGate.Permit) async throws {
        try await yieldToUser(permit)
        if case .openApp = action {} else {
            guard let seen = observation else { throw needLook }
            guard seen.inputSerial == deps.gate.userInputSerial else {
                observation = nil
                throw Refusal(message: "The user clicked or typed after your last screenshot, so it may be out of date. Take a new one before acting.")
            }
        }
        let point = pointOfInterest(action)
        await deps.presence.makeWay(for: point)
        if let point { deps.presence.showPointer(at: point, on: activeDisplay) }

        let targets = await inspect(action)
        if case .openApp(let name) = action, targets.first == .some(nil) {
            throw Refusal(message: "No installed app is called \(name).")
        }
        if try await approve(action, targets) {
            // Time passed while the user decided. Act only if the same control is still there.
            try deps.gate.requireRunning(permit)
            await deps.presence.makeWay(for: point)
            guard await inspect(action) == targets else {
                observation = nil
                throw Refusal(message: "What was under the pointer or the keyboard focus changed while the user was deciding. Look again.")
            }
        }
        phase = .acting(action.summary)
        do {
            if case .openApp = action, let app = targets.first ?? nil {
                try deps.gate.requireRunning(permit)
                try await deps.apps.open(app)
                observation = nil   // The app may now cover what was on screen.
            } else {
                try await executor.run(action, permit: permit)
            }
        } catch let stop as ActionExecutor.Interrupted {
            observation = nil
            log(.info, "\(action.summary) was cut short")
            throw Refusal(message: "The user interrupted this action. \(stop.progress) Look at the screen again before you continue.", interrupted: true)
        }
        log(.controlled, action.summary + (targets.compactMap { $0?.appName }.last.map { " in \($0)" } ?? ""))
    }

    /// Lets the user finish what they are doing. If they do not stop for a while, they have taken over.
    private func yieldToUser(_ permit: ControlGate.Permit) async throws {
        var waited = 0.0
        while deps.gate.secondsSinceUserInput < 1 {
            guard waited < 6 else {
                deps.gate.pause(.userTookOver)
                throw GateError.paused(.userTookOver)
            }
            phase = .yielding
            do { try await deps.clock.sleep(0.2) } catch { throw GateError.stopped }
            waited += 0.2
            try deps.gate.requireRunning(permit)
        }
    }

    private func pointOfInterest(_ action: AssistantAction) -> CGPoint? {
        switch action {
        case .click(_, _, let p, _), .scroll(_, _, let p, _): p ?? deps.poster.pointer
        case .drag(let a, _, _): a
        case .move(let p): p
        default: nil
        }
    }

    private func inspect(_ action: AssistantAction) async -> [TargetInfo?] {
        switch action {
        case .drag(let a, let b, _): [await deps.inspector.target(at: a), await deps.inspector.target(at: b)]
        case .type, .key: [await deps.inspector.focused()]
        case .openApp(let name): [await deps.apps.resolve(name)]
        default: if let p = pointOfInterest(action) { [await deps.inspector.target(at: p)] } else { [nil] }
        }
    }

    /// Returns true if the user was asked and agreed, false if no question was needed.
    private func approve(_ action: AssistantAction, _ targets: [TargetInfo?]) async throws -> Bool {
        let policy = ActionPolicy(level: settings.autonomy, excludedApps: settings.excludedApps)
        var allowed = grants, asked = false
        while true {
            switch policy.decide(action, targets: targets, grants: allowed) {
            case .allow: return asked
            case .deny(let why):
                log(.decision, "Blocked: \(action.summary.lowercased()). \(why)")
                throw Refusal(message: why)
            case .confirm(let question):
                let decision = await ask(question)
                asked = true
                guard decision != .decline else { throw Refusal(message: "The user declined: \(question.title) \(question.detail)") }
                guard let key = question.grantKey else { return true }
                allowed.insert(key)
                if decision == .forTask { grants.insert(key) }
            }
        }
    }

    private func ask(_ question: Confirmation) async -> ApprovalDecision {
        guard !Task.isCancelled, interjections.isEmpty else { return .decline }
        pendingApproval = question
        if case .paused = phase {} else { phase = .awaitingApproval }
        let decision = await withCheckedContinuation { approvalWaiter = $0 }
        log(.decision, (decision == .decline ? "Declined: " : "Approved: ") + question.title)
        return decision
    }
}
