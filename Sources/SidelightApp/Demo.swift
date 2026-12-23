import AppKit
import SidelightCore
import SwiftUI

// Demo mode runs the real engine, policy, approvals, drawing and speech. Only the ends are replaced: a fixed script
// stands in for the model, and input goes to the practice window instead of the Mac. Nothing is captured or sent.

/// What is on the practice desk, and where its controls are in global points.
@MainActor @Observable final class PracticeDesk {
    enum Control: String, Hashable { case field, add, share }
    var draft = ""
    var items = ["Return library books"]
    var shared = false
    var focused = false
    @ObservationIgnored var frames: [Control: CGRect] = [:]

    func reset() { draft = ""; items = ["Return library books"]; shared = false; focused = false }

    func click(_ point: CGPoint) {
        guard let hit = frames.first(where: { $0.value.contains(point) })?.key else { focused = false; return }
        press(hit)
    }

    func press(_ control: Control) {
        focused = control == .field
        switch control {
        case .field: break
        case .add: if !draft.isEmpty { items.append(draft); draft = "" }
        case .share: shared = true
        }
    }
}

/// Follows the demo's goal by looking at the desk, so it carries on correctly after a pause, an interruption or a takeover.
final class DemoModel: ModelProvider, @unchecked Sendable {
    static let item = "Water the plants"
    let destination = "the demo (a blank stand-in, nothing was captured)"
    let isLocal = true
    private let desk: PracticeDesk
    private let pace: Double
    @MainActor private var introduced = false

    init(desk: PracticeDesk, pace: Double = 0.045) { self.desk = desk; self.pace = pace }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [pace] in
                let (text, calls) = await self.next(request)
                for word in text.split(separator: " ") {
                    if Task.isCancelled { return }
                    continuation.yield(calls.isEmpty ? .text(word + " ") : .progress(word + " "))
                    try? await Task.sleep(for: .seconds(pace))
                }
                if Task.isCancelled { return }
                continuation.yield(.completed(ModelTurn(text: calls.isEmpty ? text : "", calls: calls, stop: calls.isEmpty ? .finished : .toolUse)))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor private func next(_ request: ModelRequest) -> (String, [ToolCall]) {
        guard let asked = request.messages.lastIndex(where: { if case .user = $0 { true } else { false } }) else { return ("", []) }
        let answers = request.messages[asked...].flatMap { message -> [ToolResult] in
            if case .toolResults(let r) = message { r } else { [] }
        }
        let fresh = answers.isEmpty
        if fresh { introduced = false }
        if answers.contains(where: { $0.text.contains("declined") }) {
            return ("Understood, I left that alone. You can decline any step, and I carry on without it.", [])
        }
        if answers.contains(where: { $0.text.contains("guide only") }) {
            return ("You have set me to guide only, so I can point and explain but not click.", [])
        }
        guard let field = desk.frames[.field], let add = desk.frames[.add], let share = desk.frames[.share],
              let origin = DemoCapturer.display(containing: field)?.frame.origin else {
            return ("The practice window is closed. Choose Run the demo from the menu to open it again.", [])
        }
        // Demo pictures are half the size of the display in points.
        func px(_ p: CGPoint) -> JSONValue { [.number(((p.x - origin.x) / 2).rounded()), .number(((p.y - origin.y) / 2).rounded())] }
        func region(_ r: CGRect) -> JSONValue {
            let r = r.insetBy(dx: -6, dy: -6)
            return [.number(((r.minX - origin.x) / 2).rounded()), .number(((r.minY - origin.y) / 2).rounded()),
                    .number(((r.maxX - origin.x) / 2).rounded()), .number(((r.maxY - origin.y) / 2).rounded())]
        }
        func call(_ name: String, _ input: JSONValue = [:]) -> ToolCall { ToolCall(id: "demo_\(UUID().uuidString.prefix(8))", name: name, input: input) }
        let look = call("screenshot")

        if !introduced {
            introduced = true
            desk.reset()
            return ("I can point at things on your screen. This is the practice window.", [
                look, call("draw_box", ["region": region(field), "color": "green"]),
                call("draw_label", ["coordinate": px(CGPoint(x: field.minX + 30, y: field.minY - 26)), "text": "New items go here", "color": "green"]),
                call("wait", ["duration": 1.5]),
            ])
        }
        if !desk.items.contains(Self.item) {
            if desk.draft != Self.item {
                desk.draft = ""
                return ("Now I will type an item. Move the mouse over the window or press a button there, and I let go.", [
                    look, call("erase"), call("left_click", ["coordinate": px(CGPoint(x: field.midX, y: field.midY))]), call("type", ["text": .string(Self.item)]),
                ])
            }
            return ("Adding it to the list.", [look, call("left_click", ["coordinate": px(CGPoint(x: add.midX, y: add.midY))])])
        }
        if !desk.shared {
            return ("Sharing affects other people, so I ask first.", [look, call("left_click", ["coordinate": px(CGPoint(x: share.midX, y: share.midY))])])
        }
        if !answers.contains(where: { $0.call.name == "draw_stroke" && !$0.isError }) {
            let y = share.maxY + 8
            let points = (0...8).map { i in px(CGPoint(x: share.minX + share.width * Double(i) / 8, y: y + (i % 2 == 0 ? 0 : 6))) }
            return ("", [look, call("draw_stroke", ["points": .array(points), "color": "amber"])])
        }
        return ("That is the whole loop: look, point, act, and ask before anything that matters. Now ask for something of your own.", [])
    }
}

/// Uses the real display layout but takes no pictures.
struct DemoCapturer: ScreenCapturer {
    @MainActor static func display(containing rect: CGRect) -> DisplayInfo? {
        let all = NSScreen.screens.compactMap { screen -> DisplayInfo? in
            guard let id = screen.displayID else { return nil }
            return DisplayInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id), scale: 1, isMain: CGDisplayIsMain(id) != 0)
        }
        return all.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
    }
    let desk: PracticeDesk
    /// Only the display with the practice window, so the demo's coordinates always refer to it.
    func displays() async -> [DisplayInfo] {
        await MainActor.run { (desk.frames[.field].flatMap(Self.display(containing:))).map { [$0] } ?? [] }
    }
    func capture(_ display: DisplayInfo, region: CGRect?) async throws -> Screenshot {
        Screenshot(image: ImageData(data: Data(), mediaType: "image/jpeg"),
                   size: PixelSize(width: Int(display.frame.width / 2), height: Int(display.frame.height / 2)), display: display)
    }
}

/// Delivers input to the practice window only.
final class DemoPoster: EventPoster, @unchecked Sendable {
    private let desk: PracticeDesk
    private let lock = NSLock()
    private var position = CGPoint.zero
    init(desk: PracticeDesk) { self.desk = desk }
    var isPermitted: Bool { true }
    var pointer: CGPoint { lock.withLock { position } }
    func post(_ event: InputEvent) throws {
        switch event {
        case .move(let p): lock.withLock { position = p }
        case .button(.left, down: false, at: let p, _, _): Task { @MainActor in desk.click(p) }
        case .text(let text): Task { @MainActor in if desk.focused { desk.draft += text } }
        default: break
        }
    }
}

struct DemoInspector: TargetInspector {
    let desk: PracticeDesk
    private func info(_ control: PracticeDesk.Control?) -> TargetInfo {
        let (role, label): (String, String?) = switch control {
        case .field: ("AXTextField", "New item")
        case .add: ("AXButton", "Add")
        case .share: ("AXButton", "Share list")
        case nil: ("AXWindow", nil)
        }
        return TargetInfo(appName: "Practice window", bundleID: "org.sidelight.practice", role: role, label: label)
    }
    func target(at point: CGPoint) async -> TargetInfo? {
        await MainActor.run { info(desk.frames.first { $0.value.contains(point) }?.key) }
    }
    func focused() async -> TargetInfo? { await MainActor.run { info(desk.focused ? .field : nil) } }
}

struct NoApps: AppOpener {
    func resolve(_ name: String) async -> TargetInfo? { nil }
    func open(_ app: TargetInfo) async throws {}
}

struct PracticeView: View {
    @Bindable var desk: PracticeDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Weekend list").font(.title2.weight(.semibold)).padding(.top, 22)
            HStack {
                Text(desk.draft.isEmpty ? "New item" : desk.draft)
                    .foregroundStyle(desk.draft.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(desk.focused ? Color.accentColor : .secondary.opacity(0.4), lineWidth: desk.focused ? 2 : 1))
                    .located(.field, desk)
                    .onTapGesture { desk.press(.field) }
                Button("Add") { desk.press(.add) }.located(.add, desk)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(desk.items, id: \.self) { Label($0, systemImage: "circle") }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Share list") { desk.press(.share) }.located(.share, desk)
                if desk.shared { Text("Shared. (Not really: this window is only for practice.)").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .padding(20)
        .frame(width: 460, height: 300, alignment: .topLeading)
    }
}

private extension View {
    /// Reports where a control is on screen, so the demo can point at it.
    func located(_ control: PracticeDesk.Control, _ desk: PracticeDesk) -> some View {
        background(ScreenFrameReader { desk.frames[control] = $0 })
    }
}

/// Reports a view's frame in global top-left points whenever it or its window moves.
struct ScreenFrameReader: NSViewRepresentable {
    let report: (CGRect?) -> Void
    final class Probe: NSView {
        var report: ((CGRect?) -> Void)?
        private var observer: (any NSObjectProtocol)?
        override func viewDidMoveToWindow() {
            observer.map(NotificationCenter.default.removeObserver)
            observer = window.map { w in
                NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
            }
            update()
        }
        override func layout() { super.layout(); update() }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); update() }
        func update() { report?(window.map { ScreenSpace.global($0.convertToScreen(convert(bounds, to: nil))) }) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { let v = Probe(); v.report = report; return v }
    func updateNSView(_ view: Probe, context: Context) { DispatchQueue.main.async { view.update() } }
}

/// Converts between AppKit's bottom-left space and Quartz's top-left space. The conversion is its own inverse.
@MainActor enum ScreenSpace {
    static func global(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - r.maxY, width: r.width, height: r.height)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
