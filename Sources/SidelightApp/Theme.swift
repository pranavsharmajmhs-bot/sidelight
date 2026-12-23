import AppKit
import SidelightCore
import SidelightMac
import SwiftUI

/// The look of Sidelight's own windows: dark glass, lit from its left edge by a light that shows who has control.
enum Theme {
    static let night = Color(red: 0.055, green: 0.078, blue: 0.110)
    static let foam = Color(red: 0.945, green: 0.960, blue: 0.970)
    /// For supporting text. Still easy to read on the dark glass.
    static let quiet = foam.opacity(0.7)
    static let corner: CGFloat = 22
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.16)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .rounded) }
}

/// Blurs what is behind the window, with rounded corners.
struct Glass: NSViewRepresentable {
    var corner = Theme.corner

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        if corner > 0 { view.maskImage = Self.mask(corner) }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(_ r: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

/// The light on the left edge. It rests beside the first row, travels while Sidelight thinks, swells with the user's
/// voice, and runs the full height while Sidelight has the mouse and keyboard.
struct SideLight: View {
    enum Mode: Equatable { case resting, travelling, listening(Double), full }
    let color: Color
    let mode: Mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Frames are drawn only while the light travels, so an idle panel costs nothing.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: mode != .travelling || reduceMotion)) { time in
            GeometryReader { g in
                let sweep = mode == .travelling && !reduceMotion ? 0.5 - 0.5 * cos(time.date.timeIntervalSinceReferenceDate * 2.4) : 0
                let length = length(in: g.size.height)
                let y = mode == .full ? g.size.height / 2 : min(28, g.size.height / 2) + sweep * max(0, g.size.height - 56)
                ZStack {
                    Ellipse()
                        .fill(EllipticalGradient(colors: [color.opacity(0.42), color.opacity(0.13), color.opacity(0.03), .clear], center: .center))
                        .frame(width: reach, height: mode == .full ? max(reach, g.size.height * 1.5) : reach)
                        .position(x: 0, y: y)
                    Capsule().fill(color).frame(width: 4, height: length)
                        .shadow(color: color.opacity(0.9), radius: 7)
                        .position(x: 1, y: y)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.spring, value: mode)
        .animation(.easeInOut(duration: 0.35), value: color)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var reach: CGFloat {
        switch mode {
        case .resting: 170
        case .travelling: 220
        case .listening(let level): 210 + 200 * min(max(level, 0), 1)
        case .full: 300
        }
    }

    private func length(in height: CGFloat) -> CGFloat {
        switch mode {
        case .resting: 20
        case .travelling: 34
        case .listening(let level): 24 + 26 * min(max(level, 0), 1)
        case .full: max(20, height - 2 * Theme.corner)
        }
    }
}

/// The glass and its light together.
struct Slab: View {
    let color: Color
    let mode: SideLight.Mode
    var corner = Theme.corner

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .circular)
        ZStack {
            Glass(corner: corner)
            shape.fill(Theme.night.opacity(0.82))
            SideLight(color: color, mode: mode)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom)))
    }
}

struct PillButton: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent, enabled: enabled)
    }

    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool, enabled: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.font(13, .semibold)).lineLimit(1)
                .foregroundStyle(prominent ? Theme.night : Theme.foam)
                .padding(.horizontal, 14).frame(height: 30)
                .background(prominent ? Theme.foam.opacity(hovering ? 1 : 0.92) : .white.opacity(hovering ? 0.20 : 0.12), in: Capsule())
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.4)
                .animation(Theme.quick, value: configuration.isPressed)
                .animation(Theme.quick, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

struct IconButton: View {
    let title: String, symbol: String, hint: String?, tint: Color?, action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, _ symbol: String, hint: String? = nil, tint: Color? = nil, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.hint = hint; self.tint = tint; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(tint ?? .primary.opacity(hovering ? 1 : 0.7))
                .frame(width: 28, height: 28)
                .background((tint ?? .primary).opacity(hovering && enabled ? 0.14 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help(hint.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(title)
    }
}

extension View {
    /// A text field that sits on the glass.
    func glassField() -> some View {
        textFieldStyle(.plain).font(Theme.font(13)).padding(.horizontal, 12).frame(height: 32)
            .background(.white.opacity(0.08), in: Capsule())
    }
}
