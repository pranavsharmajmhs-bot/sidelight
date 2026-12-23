import AppKit
import SidelightCore
import SwiftUI

/// One transparent, click-through window per display. Draws labels, strokes and boxes, the assistant's pointer, and a
/// red frame around the display it is controlling.
@MainActor public final class AnnotationOverlay: AnnotationSurface {
    @MainActor @Observable final class Model {
        var annotations: [Annotation] = []
        var pointer: CGPoint?
        var controlled: UInt32?
    }

    private let model = Model()
    private var windows: [UInt32: NSPanel] = [:]
    private var observer: (any NSObjectProtocol)?

    public init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    public func render(_ annotations: [Annotation]) { model.annotations = annotations; updateWindows() }

    public func showPointer(at point: CGPoint?, on display: UInt32?) {
        model.pointer = point
        model.controlled = point == nil ? nil : display
        updateWindows()
    }

    private func rebuild() {
        windows.values.forEach { $0.close() }
        windows.removeAll()
        updateWindows()
    }

    /// Windows exist only while there is something to show.
    private func updateWindows() {
        let needed = Set(model.annotations.map(\.displayID)).union(model.controlled.map { [$0] } ?? [])
        for (id, window) in windows where !needed.contains(id) { window.close(); windows[id] = nil }
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  needed.contains(id), windows[id] == nil else { continue }
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = NSHostingView(rootView: AnnotationCanvas(model: model, displayID: id, origin: CGDisplayBounds(id).origin))
            view.setAccessibilityElement(false)
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            windows[id] = panel
        }
    }
}

public extension InkColor {
    var color: Color {
        switch self {
        case .amber: Color(red: 1.0, green: 0.72, blue: 0.22)
        case .red: Color(red: 0.96, green: 0.32, blue: 0.30)
        case .green: Color(red: 0.25, green: 0.80, blue: 0.56)
        case .blue: Color(red: 0.36, green: 0.62, blue: 1.0)
        }
    }
}

struct AnnotationCanvas: View {
    let model: AnnotationOverlay.Model
    let displayID: UInt32
    let origin: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.annotations.filter { $0.displayID == displayID }) { AnnotationView(annotation: $0, origin: origin) }
            if model.controlled == displayID {
                RoundedRectangle(cornerRadius: 10).strokeBorder(InkColor.red.color.opacity(0.55), lineWidth: 14).blur(radius: 12).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 10).strokeBorder(InkColor.red.color, lineWidth: 2.5).ignoresSafeArea()
                if let p = model.pointer {
                    Circle().strokeBorder(InkColor.red.color, lineWidth: 2.5).frame(width: 34, height: 34)
                        .position(x: p.x - origin.x, y: p.y - origin.y).animation(.easeOut(duration: 0.18), value: p)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct AnnotationView: View {
    let annotation: Annotation
    let origin: CGPoint
    @State private var progress = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .onAppear {
                if reduceMotion { progress = 1 } else { withAnimation(.easeInOut(duration: 0.55)) { progress = 1 } }
            }
    }

    @ViewBuilder private var content: some View {
        let ink = annotation.color.color
        switch annotation.shape {
        case .label(let p, let text):
            LabelMarker(text: text, ink: ink, point: CGPoint(x: p.x - origin.x, y: p.y - origin.y)).opacity(progress)
        case .stroke(let points):
            line(Self.smooth(points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }), ink)
        case .box(let r):
            line(Path(roundedRect: r.offsetBy(dx: -origin.x, dy: -origin.y), cornerRadius: 6), ink)
        }
    }

    /// A dark edge under the ink keeps it readable on any background.
    private func line(_ path: Path, _ ink: Color) -> some View {
        let drawn = path.trimmedPath(from: 0, to: progress)
        return ZStack {
            drawn.stroke(.black.opacity(0.45), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            drawn.stroke(ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
    }

    /// Passes a smooth curve through every point.
    static func smooth(_ p: [CGPoint]) -> Path {
        var path = Path()
        guard let first = p.first else { return path }
        path.move(to: first)
        guard p.count > 2 else { p.dropFirst().forEach { path.addLine(to: $0) }; return path }
        for i in 0..<(p.count - 1) {
            let a = p[max(i - 1, 0)], b = p[i], c = p[i + 1], d = p[min(i + 2, p.count - 1)]
            path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                          control2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
        }
        return path
    }
}

/// A dot on the spot and a tag beside it, flipped at screen edges so that it stays visible.
private struct LabelMarker: View {
    let text: String
    let ink: Color
    let point: CGPoint
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { area in
            let right = point.x + 16 + size.width < area.size.width
            let y = min(max(point.y, size.height / 2 + 4), area.size.height - size.height / 2 - 4)
            ZStack {
                Circle().fill(ink).overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 1.5)).frame(width: 14, height: 14).position(point)
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.88))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: 280).fixedSize()
                    .background(ink, in: RoundedRectangle(cornerRadius: 7))
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .background(GeometryReader { g in Color.clear.onAppear { size = g.size } })
                    .position(x: right ? point.x + 14 + size.width / 2 : point.x - 14 - size.width / 2, y: y)
            }
        }
    }
}
