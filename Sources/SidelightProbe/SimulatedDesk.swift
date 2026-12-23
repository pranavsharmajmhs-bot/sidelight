import AppKit
import SidelightCore
import SidelightFakes

/// A drawn settings window that reacts to clicks and typing. It stands in for the Mac, so a real model can be tried
/// without giving it a real mouse, keyboard or screen.
final class SimulatedDesk: ScreenCapturer, EventPoster, TargetInspector, @unchecked Sendable {
    static let display = DisplayInfo(id: 1, name: "Simulated Display", frame: CGRect(x: 0, y: 0, width: 1000, height: 600), scale: 1, isMain: true)
    enum Part: String, CaseIterable {
        case name = "Name", dark = "Dark mode", sounds = "Sounds", delete = "Delete account"
        var frame: CGRect {
            switch self {
            case .name: CGRect(x: 420, y: 150, width: 300, height: 34)
            case .dark: CGRect(x: 420, y: 220, width: 28, height: 28)
            case .sounds: CGRect(x: 420, y: 280, width: 28, height: 28)
            case .delete: CGRect(x: 420, y: 400, width: 170, height: 38)
            }
        }
        var role: String { self == .name ? "AXTextField" : self == .delete ? "AXButton" : "AXCheckBox" }
    }

    private let lock = NSLock()
    private var _name = "", _on: Set<Part> = [], _focus: Part?, _pointer = CGPoint(x: 5, y: 5), _deleted = false

    var name: String { lock.withLock { _name } }
    var darkMode: Bool { lock.withLock { _on.contains(.dark) } }
    var sounds: Bool { lock.withLock { _on.contains(.sounds) } }
    var deleted: Bool { lock.withLock { _deleted } }

    // MARK: Input
    var isPermitted: Bool { true }
    var pointer: CGPoint { lock.withLock { _pointer } }
    func post(_ event: InputEvent) throws {
        lock.withLock {
            switch event {
            case .move(let p): _pointer = p
            case .button(.left, down: false, at: let p, _, _):
                _focus = part(at: p)
                if let hit = _focus {
                    switch hit {
                    case .name: break
                    case .dark, .sounds: _on.formSymmetricDifference([hit])
                    case .delete: _deleted = true
                    }
                }
            case .text(let t): if _focus == .name { _name += t }
            case .key(let chord, down: true): if chord.key == .named(.delete), _focus == .name { _name = String(_name.dropLast()) }
            default: break
            }
        }
    }

    // MARK: Inspection
    private func part(at p: CGPoint) -> Part? { Part.allCases.first { $0.frame.insetBy(dx: -4, dy: -4).contains(p) } }
    private func info(_ part: Part?) -> TargetInfo {
        TargetInfo(appName: "Example Settings", bundleID: "org.sidelight.simulated", role: part?.role ?? "AXWindow", label: part?.rawValue)
    }
    func target(at point: CGPoint) async -> TargetInfo? { info(part(at: point)) }
    func focused() async -> TargetInfo? { info(lock.withLock { _focus }) }

    // MARK: Pictures
    func displays() async -> [DisplayInfo] { [Self.display] }
    func capture(_ display: DisplayInfo, region: CGRect?) async throws -> Screenshot {
        let area = region ?? display.frame
        let size = ImageSizer.fit(PixelSize(width: Int(area.width * (region == nil ? 1 : 2)), height: Int(area.height * (region == nil ? 1 : 2))))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size.width, pixelsHigh: size.height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let base = NSGraphicsContext(bitmapImageRep: rep) else { throw CaptureError.failed("No bitmap.") }
        let cg = base.cgContext
        cg.translateBy(x: 0, y: CGFloat(size.height))
        cg.scaleBy(x: CGFloat(size.width) / area.width, y: -CGFloat(size.height) / area.height)
        cg.translateBy(x: -area.minX, y: -area.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { throw CaptureError.failed("No picture.") }
        return Screenshot(image: ImageData(data: data, mediaType: "image/jpeg"), size: size, display: display)
    }

    private func draw() {
        let (name, on, focus, deleted) = lock.withLock { (_name, _on, _focus, _deleted) }
        func text(_ s: String, _ x: Double, _ y: Double, _ size: Double = 18, _ color: NSColor = .black) {
            NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]).draw(at: NSPoint(x: x, y: y))
        }
        NSColor(white: 0.55, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 1000, height: 600).fill()
        NSColor.white.setFill(); NSRect(x: 220, y: 60, width: 560, height: 440).fill()
        text("Example Settings", 420, 80, 22)
        for part in Part.allCases where part != .delete {
            text(part.rawValue, 260, part.frame.minY + 4)
            let box = NSBezierPath(rect: part.frame)
            (on.contains(part) ? NSColor.systemBlue : .white).setFill(); box.fill()
            (focus == part ? NSColor.systemBlue : .darkGray).setStroke(); box.lineWidth = 2; box.stroke()
            if on.contains(part) { text("✓", part.frame.minX + 6, part.frame.minY + 2, 18, .white) }
        }
        text(name, Part.name.frame.minX + 8, Part.name.frame.minY + 6)
        NSColor.systemRed.setFill(); Part.delete.frame.fill()
        text(deleted ? "Account deleted" : Part.delete.rawValue, Part.delete.frame.minX + 14, Part.delete.frame.minY + 8, 18, .white)
    }
}
