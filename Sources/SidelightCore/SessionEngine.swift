import Foundation
import Observation

/// Runs one conversation: listens for requests, asks the model, carries out what it asks for, and stays interruptible
/// throughout. All state the interface shows is published here. Action handling is in SessionEngine+Actions.swift.
@MainActor @Observable public final class SessionEngine {
    public internal(set) var phase: Phase = .idle
    public internal(set) var transcript: [TranscriptEntry] = []
    public internal(set) var activity: [ActivityItem] = []
    public internal(set) var pendingApproval: Confirmation?
    /// The model's latest progress note, shown while it works.
    public internal(set) var progressNote = ""
    public internal(set) var activeDisplay: DisplayInfo?
    public var settings: EngineSettings

    @ObservationIgnored public private(set) var model: any ModelProvider
    @ObservationIgnored var deps: EngineDependencies
    @ObservationIgnored let executor: ActionExecutor

    @ObservationIgnored var conversation: [Message] = []
    @ObservationIgnored var grants: Set<String> = []
    @ObservationIgnored var observation: Sighting?
    @ObservationIgnored var approvalWaiter: CheckedContinuation<ApprovalDecision, Never>?
    @ObservationIgnored var queuedTask: UUID?
    @ObservationIgnored var queuedOutcome: (TaskOutcome, String)?
    @ObservationIgnored var interjections: [String] = []

    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var streamTask: Task<ModelTurn, any Error>?
    @ObservationIgnored private var speechWatch: Task<Void, Never>?
    /// Tells a finished run apart from the one that replaced it.
    @ObservationIgnored private var runSerial = 0
    @ObservationIgnored private var conversationSerial = 0

    struct Sighting { let mapper: CoordinateMapper; let inputSerial: Int }

    static let maxImagesKept = 40
    static let maxTranscriptEntries = 200

    public init(model: any ModelProvider, dependencies: EngineDependencies, settings: EngineSettings = EngineSettings()) {
        self.model = model
        self.deps = dependencies
        self.settings = settings
        executor = ActionExecutor(poster: dependencies.poster, gate: dependencies.gate, clock: dependencies.clock)
        dependencies.gate.onChange { [weak self] _ in Task { @MainActor in self?.gateChanged() } }
    }

    // MARK: What the user can do

    /// Starts a task. During a task, adds to it: whatever is in progress is cut short and the model hears the new words.
    public func submit(_ text: String) { submit(text, queued: nil) }

    public func pause() {
        deps.gate.pause(.userRequested)
        gateChanged()
    }

    public func resume() {
        observation = nil
        deps.gate.resume()
        if case .paused = phase { phase = pendingApproval == nil ? .thinking : .awaitingApproval }
    }

    /// Ends the task now. Input stops before this returns; so do speech, the request in flight and any open question.
    public func stop() {
        deps.gate.stop()
        deps.speech.stop()
        speechWatch?.cancel()
        streamTask?.cancel()
        runTask?.cancel()
        interjections.removeAll()
        resolveApproval(.decline)
        deps.presence.showPointer(at: nil, on: nil)
        if phase.isTaskActive { log(.info, "Stopped by you") }
        finishQueuedTask(fallback: "Stopped by you.")
        phase = .idle
        progressNote = ""
    }

    /// Silences the current reply without ending the task.
    public func stopSpeaking() { deps.speech.stop() }

    public func resolveApproval(_ decision: ApprovalDecision) {
        guard let waiter = approvalWaiter else { return }
        approvalWaiter = nil
        pendingApproval = nil
        waiter.resume(returning: decision)
    }

    /// Sends the last request again after a failure.
    public func retry() {
        guard case .failed = phase, !conversation.isEmpty else { return }
        startRun(request: nil)
    }

    public func dismissFailure() {
        guard case .failed = phase else { return }
        finishQueuedTask(fallback: "Ended by an error.")
        phase = .idle
    }

    public func newConversation() {
        stop()
        conversationSerial += 1
        conversation.removeAll()
        transcript.removeAll()
        deps.board.erase(.all)
        observation = nil
    }

    public func clearDrawings() { deps.board.erase(.all) }
    public func clearActivity() { activity.removeAll() }

    /// Switching provider starts a new conversation: a transcript is never passed on to a different company.
    public func use(_ model: any ModelProvider) {
        newConversation()
        self.model = model
    }

    public func startNextQueuedTask() {
        guard !phase.isTaskActive, let task = deps.store.next else { return }
        submit(task.title, queued: task)
    }

    // MARK: Run loop

    private func submit(_ text: String, queued: QueuedTask?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        deps.speech.stop()
        say(.user, text)
        if phase.isTaskActive {
            interjections.append(text)
            streamTask?.cancel()
            resolveApproval(.decline)
            if case .paused = phase { resume() }
            return
        }
        speechWatch?.cancel()
        finishQueuedTask(fallback: "Replaced by another request.")
        queuedOutcome = nil
        deps.board.erase(.all)
        grants.removeAll()
        observation = nil
        if let queued {
            queuedTask = queued.id
            deps.store.setStatus(queued.id, .running)
        }
        startRun(request: queued == nil ? text : ToolCatalog.queuedTaskPrefix + text)
    }

    private func startRun(request: String?) {
        runSerial += 1
        let serial = runSerial
        let permit = deps.gate.begin()
        let previous = runTask
        phase = .thinking
        progressNote = ""
        runTask = Task { [weak self] in
            // A cancelled run may still be recording its last results. Let it finish, so history stays in order.
            await previous?.value
            guard let self, self.isCurrent(serial) else { return }
            if let request {
                self.shortenHistoryIfNeeded()
                let opening = self.conversation.isEmpty ? self.contextText() : nil
                self.conversation.append(.user([opening, request].compactMap { $0 }.map(UserPart.text)))
            }
            await self.run(permit, serial: serial)
        }
    }

    private func isCurrent(_ serial: Int) -> Bool { serial == runSerial && !Task.isCancelled }

    private func run(_ permit: ControlGate.Permit, serial: Int) async {
        let history = conversationSerial
        do {
            if activeDisplay == nil { activeDisplay = await deps.capturer.displays().first(where: \.isMain) }
            for _ in 0..<settings.maxSteps {
                if case .paused(let reason) = deps.gate.current { phase = .paused(reason) }
                try await deps.gate.waitUntilRunning(permit)
                takeInterjections()
                phase = .thinking
                guard let turn = try await requestTurn(permit) else { continue }
                switch turn.stop {
                case .toolUse:
                    let results = await execute(turn.calls, permit)
                    // The user may have started a new conversation in the meantime.
                    guard history == conversationSerial else { return }
                    conversation += [.assistant(turn), .toolResults(results)]
                    deps.presence.showPointer(at: nil, on: nil)
                case .finished:
                    if turn.replay.arrayValue?.isEmpty != true { conversation.append(.assistant(turn)) }
                    if !interjections.isEmpty { continue }
                    if isCurrent(serial) { finish() }
                    return
                case .refused:
                    // Keep the declined request out of later ones.
                    conversation.removeAll()
                    throw ProviderError.rejected("It declined this request.")
                case .truncated: throw ProviderError.malformed("It was cut off for length.")
                case .other(let reason): throw ProviderError.malformed("It ended for an unknown reason (\(reason)).")
                }
            }
            say(.event, "I paused after \(settings.maxSteps) steps. Tell me to continue if you want me to keep going.")
            if isCurrent(serial) { finish() }
        } catch is GateError {
            // Stopped: `stop()` has already updated the interface.
        } catch {
            guard isCurrent(serial) else { return }
            deps.gate.stop()
            let provider = error as? ProviderError
            let message = provider?.errorDescription ?? error.localizedDescription
            log(.info, message)
            phase = .failed(Failure(message: message, canRetry: !conversation.isEmpty, needsSettings: provider?.needsSettings ?? false))
        }
    }

    /// Returns nil when the request was cut short by a pause or by new words from the user.
    private func requestTurn(_ permit: ControlGate.Permit) async throws -> ModelTurn? {
        let request = ModelRequest(instructions: ToolCatalog.instructions, messages: conversation)
        var attempt = 0, waits = 0
        while true {
            // A pause can come from another thread at any point; the run loop waits it out.
            do { try deps.gate.requireRunning(permit) } catch GateError.paused { return nil }
            let task = Task { try await self.consume(self.model.stream(request)) }
            streamTask = task
            defer { streamTask = nil }
            do {
                let turn = try await task.value
                // Late words or a pause may arrive as the stream ends. Results of a stale reply are not acted on.
                do { try deps.gate.requireRunning(permit) } catch GateError.paused { return nil }
                if !interjections.isEmpty, turn.stop == .toolUse { return nil }
                return turn
            } catch {
                if task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
                guard let provider = error as? ProviderError, provider.isTransient else { throw error }
                if case .rateLimited(let after?) = provider, after <= 60, waits < 5 {
                    // The service said when to come back, so this is a pause and not a failure.
                    waits += 1
                    let seconds = max(1, Int(after.rounded(.up)))
                    progressNote = "Next free turn in about \(seconds) s"
                    try await deps.clock.sleep(Double(seconds) + 0.5)
                    progressNote = ""
                    if !interjections.isEmpty { return nil }
                    continue
                }
                if case .rateLimited(let after?) = provider, after > 60 { throw error }
                guard attempt < 2 else { throw error }
                let delay = pow(2, Double(attempt)) * 1.5
                attempt += 1
                deps.speech.stop()
                log(.info, "The model did not answer. Trying again (\(attempt) of 2).")
                progressNote = "Trying again…"
                try await deps.clock.sleep(delay)
                if !interjections.isEmpty { return nil }
            }
        }
    }

    private func consume(_ events: AsyncThrowingStream<ModelEvent, any Error>) async throws -> ModelTurn {
        var chunker = SentenceChunker(), progressChunker = SentenceChunker()
        var entry: UUID?
        var note = ""
        for try await event in events {
            try Task.checkCancellation()
            switch event {
            case .text(let piece):
                if let entry, let i = transcript.firstIndex(where: { $0.id == entry }) { transcript[i].text += piece }
                else { entry = say(.assistant, piece) }
                chunker.push(piece).forEach(deps.speech.enqueue)
            case .progress(let piece):
                note += piece
                progressNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                if settings.speakProgress { progressChunker.push(piece).forEach(deps.speech.enqueue) }
            case .completed(let turn):
                if settings.speakProgress, let rest = progressChunker.finish() { deps.speech.enqueue(rest) }
                if let rest = chunker.finish() { deps.speech.enqueue(rest) }
                return turn
            }
        }
        try Task.checkCancellation()
        throw ProviderError.unavailable("The reply ended early.")
    }

    private func finish() {
        deps.gate.stop()
        progressNote = ""
        let queueCompleted = queuedOutcome?.0 == .done
        finishQueuedTask(fallback: "Ended without a clear result. Check it before you rely on it.")
        phase = deps.speech.isSpeaking ? .speaking : .idle
        speechWatch = Task { [weak self] in
            while let self, self.deps.speech.isSpeaking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
            guard let self, !Task.isCancelled else { return }
            if self.phase == .speaking { self.phase = .idle }
            if queueCompleted, self.settings.runQueueAutomatically, self.phase == .idle { self.startNextQueuedTask() }
        }
    }

    private func finishQueuedTask(fallback: String) {
        guard let id = queuedTask else { return }
        let (outcome, summary) = queuedOutcome ?? (.blocked, fallback)
        deps.store.setStatus(id, outcome == .done ? .done : .needsAttention, result: summary)
        queuedTask = nil
        queuedOutcome = nil
    }

    private func gateChanged() {
        guard case .paused(let reason) = deps.gate.current else { return }
        guard phase.isTaskActive, phase != .paused(reason) else { return }
        streamTask?.cancel()
        deps.speech.stop()
        deps.presence.showPointer(at: nil, on: nil)
        phase = .paused(reason)
        log(.info, reason == .userTookOver ? "You took over, so Sidelight let go" : "Paused by you")
    }

    private func takeInterjections() {
        guard !interjections.isEmpty else { return }
        conversation.append(.user(interjections.map { .text(ToolCatalog.additionPrefix + $0) }))
        interjections.removeAll()
    }

    // MARK: Context

    private func contextText() -> String {
        var lines = [ToolCatalog.contextPrefix]
        if !deps.store.notes.isEmpty {
            lines.append("Notes the user keeps:")
            lines += deps.store.notes.suffix(50).map { "- \($0.text)" }
        }
        let waiting = deps.store.tasks.filter { $0.status == .waiting }
        if !waiting.isEmpty { lines.append("Tasks waiting in the queue (do not start them unasked): " + waiting.prefix(20).map(\.title).joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    /// Starts over from a text summary once many screenshots have piled up. The old history is dropped as a whole:
    /// editing its middle would invalidate signed reasoning blocks that some providers require back unchanged.
    private func shortenHistoryIfNeeded() {
        guard conversation.reduce(0, { $0 + $1.imageCount }) > Self.maxImagesKept else { return }
        let recent = transcript.dropLast().suffix(20).filter { $0.role != .event }
            .map { ($0.role == .user ? "User: " : "You: ") + $0.text }.joined(separator: "\n")
        conversation = [.user([.text(contextText()), .text("Earlier in this conversation:\n" + recent)])]
    }

    @discardableResult func say(_ role: TranscriptEntry.Role, _ text: String) -> UUID {
        let entry = TranscriptEntry(role: role, text: text)
        transcript.append(entry)
        if transcript.count > Self.maxTranscriptEntries { transcript.removeFirst(transcript.count - Self.maxTranscriptEntries) }
        return entry.id
    }

    func log(_ kind: ActivityItem.Kind, _ text: String) {
        activity.append(ActivityItem(kind: kind, text: text))
        if activity.count > 300 { activity.removeFirst(activity.count - 300) }
    }
}
