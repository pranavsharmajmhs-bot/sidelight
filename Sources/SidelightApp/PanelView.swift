import SidelightCore
import SidelightMac
import SwiftUI

/// Ships carry a green light on one side and a red one on the other. Here green means that you have control,
/// amber that Sidelight is looking or thinking, and red that it is using your mouse or keyboard.
enum Lamp {
    static let green = InkColor.green.color, amber = InkColor.amber.color, red = InkColor.red.color

    static func color(_ phase: Phase) -> Color {
        switch phase {
        case .acting: red
        case .thinking, .awaitingApproval, .yielding: amber
        case .idle, .speaking, .paused: green
        case .failed: .secondary
        }
    }

    static func color(_ phase: Phase, listening: Bool) -> Color { listening ? green : color(phase) }

    static func title(_ phase: Phase) -> String {
        switch phase {
        case .idle: "Ready"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .acting(let what): what
        case .yielding: "Waiting while you type or click"
        case .awaitingApproval: "Needs your answer"
        case .paused(.userTookOver): "You took over. Paused."
        case .paused(.userRequested): "Paused"
        case .failed: "Something went wrong"
        }
    }
}

struct PanelView: View {
    @Bindable var model: AppModel
    @State var drawer: Drawer?
    /// Keeps the panel open, for the self-check.
    var pinned = false
    @State private var leaving: Task<Void, Never>?
    @State private var draft = ""
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Drawer: String, CaseIterable, Identifiable {
        case queue = "Queue", notes = "Notes", record = "Record"
        var id: String { rawValue }
    }

    private var engine: SessionEngine { model.engine }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if isExpanded { content.frame(width: PanelController.width) } else { small }
            }
            .fixedSize(horizontal: true, vertical: true)
            .background(GeometryReader { g in Color.clear.preference(key: PanelSize.self, value: g.size) })
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isExpanded)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(HoverReader(report: hover))
        .background(Slab(color: Lamp.color(engine.phase, listening: model.voice.isListening), mode: light))
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .circular))
        .environment(\.colorScheme, .dark)
        .tint(Lamp.green)
        .onChange(of: presence.focusRequests) {
            // The text field may only appear with this change, so give it a moment.
            Task { try? await Task.sleep(for: .milliseconds(40)); typing = true }
        }
        .onChange(of: engine.pendingApproval) { _, question in
            guard let question else { return }
            NSAccessibility.post(element: model.panel.window, notification: .announcementRequested,
                                 userInfo: [.announcement: question.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        .onChange(of: engine.phase) { old, new in
            // Long answers stay open long enough to read.
            if new == .idle, old != .idle { presence.linger(min(30, max(8, Double(engine.transcript.last?.text.count ?? 0) / 14))) }
        }
    }

    private var presence: PanelPresence { model.panel.presence }

    /// Small unless there is a reason to be open: the user is here, or there is something to read or answer.
    private var isExpanded: Bool {
        if pinned || drawer != nil || presence.lingering || !isBlank || (typing && presence.isKey) || NSWorkspace.shared.isVoiceOverEnabled { return true }
        if model.voice.isListening || model.voice.problem != nil { return true }
        return switch engine.phase {
        case .awaitingApproval, .speaking, .paused, .failed: true
        case .idle: presence.hovering || presence.isKey
        // While it works, the pointer may cross the panel. Growing then could cover what is about to be clicked.
        case .thinking, .acting, .yielding: false
        }
    }

    /// True while a mouse button is down, as in selecting text, or a menu is open.
    private static var isMouseBusy: Bool { NSEvent.pressedMouseButtons != 0 || RunLoop.main.currentMode == .eventTracking }

    private func hover(_ inside: Bool) {
        leaving?.cancel()
        if inside { presence.hovering = true; return }
        // A short grace period, so that brushing past the edge does not make it flicker.
        leaving = Task {
            repeat { try? await Task.sleep(for: .milliseconds(450)) } while !Task.isCancelled && Self.isMouseBusy
            if !Task.isCancelled { presence.hovering = false }
        }
    }

    /// All that shows while Sidelight rests or works.
    private var small: some View {
        HStack(spacing: 6) {
            Button { model.panel.show(takingFocus: true) } label: {
                Text(smallTitle).font(Theme.font(13, .semibold)).lineLimit(1).fixedSize()
                    .contentTransition(.opacity).animation(Theme.quick, value: smallTitle)
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open Sidelight")
            .accessibilityLabel("Open Sidelight. \(smallTitle)")
            if engine.phase.isTaskActive {
                IconButton("Pause", "pause.fill", hint: HotKeys.Action.pause.symbols) { model.togglePause() }
                IconButton("Stop", "stop.fill", hint: HotKeys.Action.stop.symbols, tint: Lamp.red) { model.stop() }
            } else {
                IconButton("Talk", "mic.fill", hint: HotKeys.Action.talk.symbols) { model.toggleVoice() }
            }
        }
        .padding(.leading, 18).padding(.trailing, 6).frame(height: 40)
        .foregroundStyle(Theme.foam)
    }

    private var smallTitle: String {
        let isWaiting = engine.phase == .thinking && !engine.progressNote.isEmpty
        let title = isWaiting ? engine.progressNote : Lamp.title(engine.phase)
        return title.count > 36 ? title.prefix(35) + "…" : title
    }

    /// One row at rest. A header, the conversation and any question unfold above it when there is something to show.
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isOpen {
                header.transition(.opacity)
                if !engine.transcript.isEmpty { TranscriptView(entries: engine.transcript).transition(.opacity) }
                if !engine.progressNote.isEmpty, engine.phase.isTaskActive {
                    Text(engine.progressNote).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .padding(.horizontal, 20).padding(.bottom, 12)
                }
                if let question = engine.pendingApproval {
                    ApprovalCard(question: question) { engine.resolveApproval($0) }
                        .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 10)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
                }
                if case .failed(let failure) = engine.phase { failureCard(failure).padding(.horizontal, 12).padding(.bottom, 10) }
            }
            if let problem = model.voice.problem {
                notice(problem) { model.voice.clearProblem() }
            } else if let missing = model.missing {
                HStack {
                    Text(missing).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Settings") { model.openSettings() }.buttonStyle(PillButton())
                }.padding(.leading, 20).padding(.trailing, 12).padding(.top, isOpen ? 0 : 12).padding(.bottom, 4)
            }
            composer
            if let drawer {
                DrawerView(model: model, drawer: Binding(get: { drawer }, set: { self.drawer = $0 })).transition(.opacity)
            }
        }
        .foregroundStyle(Theme.foam)
        .animation(reduceMotion ? nil : Theme.spring, value: isOpen)
        .animation(reduceMotion ? nil : Theme.spring, value: drawer)
        .animation(reduceMotion ? nil : Theme.spring, value: engine.pendingApproval)
        .animation(reduceMotion ? nil : Theme.spring, value: engine.transcript.count)
    }

    private var isOpen: Bool { engine.phase != .idle || !engine.transcript.isEmpty }
    private var isPaused: Bool { if case .paused = engine.phase { true } else { false } }

    private var light: SideLight.Mode {
        if model.voice.isListening { return .listening(model.voice.level) }
        return switch engine.phase {
        case .acting: .full
        case .thinking: .travelling
        default: .resting
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(Lamp.title(engine.phase)).font(Theme.font(14, .semibold)).lineLimit(1).truncationMode(.middle)
                .contentTransition(.opacity).animation(Theme.quick, value: engine.phase)
                .accessibilityLabel("Sidelight: \(Lamp.title(engine.phase))")
            Spacer(minLength: 4)
            if engine.phase.isTaskActive {
                IconButton(isPaused ? "Resume" : "Pause", isPaused ? "play.fill" : "pause.fill", hint: HotKeys.Action.pause.symbols) { model.togglePause() }
            }
            if engine.phase.isTaskActive || engine.phase == .speaking {
                IconButton("Stop", "stop.fill", hint: "\(HotKeys.Action.stop.symbols), or Esc while it is in control", tint: Lamp.red) { model.stop() }
            }
        }
        .frame(height: 28)
        .padding(.leading, 20).padding(.trailing, 12).padding(.top, 14).padding(.bottom, 10)
    }

    private var composer: some View {
        HStack(alignment: .center, spacing: 4) {
            TalkButton(isListening: model.voice.isListening, level: model.voice.level) { model.toggleVoice() }
                .padding(.trailing, 6)
            if model.voice.isListening {
                Text(model.voice.heard.isEmpty ? "Listening…" : model.voice.heard)
                    .font(Theme.font(15))
                    .foregroundStyle(model.voice.heard.isEmpty ? Theme.quiet : Theme.foam)
                    .lineLimit(3).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                IconButton("Discard what I said", "xmark") { model.voice.cancel() }
            } else {
                TextField(engine.phase.isTaskActive ? "Add to this task or change it" : "Ask, or say what to do", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).font(Theme.font(15)).lineLimit(1...4).focused($typing)
                    .onSubmit(send)
                    .accessibilityLabel("Request")
                if !isBlank {
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.night)
                            .frame(width: 28, height: 28).background(Theme.foam, in: Circle())
                    }
                    .buttonStyle(.plain).help("Send").accessibilityLabel("Send")
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                }
            }
            IconButton(drawer == nil ? "Show queue, notes and record" : "Hide queue, notes and record", drawer == nil ? "chevron.down" : "chevron.up") {
                drawer = drawer == nil ? .queue : nil
            }
            more
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .animation(reduceMotion ? nil : Theme.spring, value: isBlank)
    }

    private var more: some View {
        Menu {
            Button("New conversation") { engine.newConversation() }
            Button("Clear drawings") { engine.clearDrawings() }
            Button(model.preferences.muted ? "Speak replies" : "Mute replies") { model.preferences.muted.toggle(); model.applySettings() }
            Divider()
            Button("Run the demo") { model.runDemo() }
            Button("Settings…") { model.openSettings() }
            Button("Hide panel") { model.panel.hide() }
        } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(Theme.quiet).frame(width: 28, height: 28).accessibilityLabel("More")
    }

    private var isBlank: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        typing = false
        presence.settle()
        model.send(text)
    }

    private func failureCard(_ failure: Failure) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(failure.message).font(Theme.font(14)).fixedSize(horizontal: false, vertical: true)
            HStack {
                if failure.needsSettings { Button("Open Settings") { model.openSettings() }.buttonStyle(PillButton(prominent: true)) }
                if failure.canRetry { Button("Try again") { engine.retry() }.buttonStyle(PillButton(prominent: !failure.needsSettings)) }
                Spacer()
                Button("Dismiss") { engine.dismissFailure() }.buttonStyle(PillButton())
            }
        }
        .padding(14).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private func notice(_ text: String, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Text(text).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            Spacer()
            IconButton("Dismiss", "xmark", action: dismiss)
        }.padding(.leading, 20).padding(.trailing, 12).padding(.top, isOpen ? 0 : 12)
    }
}

/// The microphone turns into five bars that follow the user's voice.
struct TalkButton: View {
    let isListening: Bool
    let level: Double
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let shape = [0.45, 0.8, 1.0, 0.7, 0.4]

    var body: some View {
        Button(action: action) {
            ZStack {
                if isListening {
                    HStack(spacing: 2.5) {
                        ForEach(Self.shape.indices, id: \.self) { i in
                            Capsule().fill(Theme.night).frame(width: 2.5, height: 4 + 15 * Self.shape[i] * min(max(level, 0.08), 1))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
                    .transition(.opacity)
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.foam).transition(.opacity)
                }
            }
            .frame(width: 34, height: 34)
            .background(isListening ? Lamp.green : .white.opacity(hovering ? 0.2 : 0.12), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(reduceMotion ? nil : Theme.spring, value: isListening)
        .help("\(isListening ? "Send what I said" : "Talk") (\(HotKeys.Action.talk.symbols))")
        .accessibilityLabel(isListening ? "Stop listening and send" : "Talk")
    }
}

struct TranscriptView: View {
    let entries: [TranscriptEntry]
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in line(entry).id(entry.id).transition(.opacity) }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h } })
            }
            .frame(height: min(max(height, 20), 240))
            .onChange(of: entries.last) { _, last in if let last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onAppear { if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
    }

    @ViewBuilder private func line(_ entry: TranscriptEntry) -> some View {
        switch entry.role {
        case .user:
            Text(entry.text).font(Theme.font(14)).textSelection(.enabled).padding(.horizontal, 13).padding(.vertical, 8)
                .background(.white.opacity(0.11), in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 5, topTrailingRadius: 16))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
                .accessibilityLabel("You: \(entry.text)")
        case .assistant: Text(entry.text).font(Theme.font(15)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .event: Text(entry.text).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ApprovalCard: View {
    let question: Confirmation
    let decide: (ApprovalDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question.title).font(Theme.font(15, .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(question.detail).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if question.grantKey != nil {
                    Button("Allow for this task") { decide(.forTask) }.buttonStyle(PillButton(prominent: true))
                    Button("Just once") { decide(.once) }.buttonStyle(PillButton())
                } else {
                    Button("Allow once") { decide(.once) }.buttonStyle(PillButton(prominent: true))
                }
                Spacer()
                Button("Decline") { decide(.decline) }.buttonStyle(PillButton())
            }.padding(.top, 6)
        }
        .padding(14)
        .background(Lamp.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .help("\(HotKeys.Action.approve.symbols) allows once")
    }
}
