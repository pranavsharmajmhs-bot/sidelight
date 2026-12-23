import CoreGraphics
import Foundation

/// A display in the global coordinate space used by Quartz events: points, origin at the top left of the main
/// display, y growing downwards. Displays left of or above the main one have negative origins.
public struct DisplayInfo: Sendable, Equatable, Identifiable {
    public let id: UInt32
    public let name: String
    public let frame: CGRect
    public let scale: CGFloat
    public let isMain: Bool

    public init(id: UInt32, name: String, frame: CGRect, scale: CGFloat, isMain: Bool) {
        self.id = id; self.name = name; self.frame = frame; self.scale = scale; self.isMain = isMain
    }
}

public struct PixelSize: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}

public enum ImageSizer {
    /// The largest aspect-preserving size within an edge limit and a budget of 28-pixel tiles.
    /// Images are sized here, before upload, so that coordinates in the model's reply need only one conversion.
    public static func fit(_ size: PixelSize, maxEdge: Int = 1568, maxTiles: Int = 1568) -> PixelSize {
        func fits(_ w: Int, _ h: Int) -> Bool {
            let tw = (w + 27) / 28, th = (h + 27) / 28
            return tw * 28 <= maxEdge && th * 28 <= maxEdge && tw * th <= maxTiles
        }
        guard size.width > 0, size.height > 0 else { return PixelSize(width: 1, height: 1) }
        if fits(size.width, size.height) { return size }
        let aspect = Double(size.height) / Double(size.width)
        func height(_ w: Int) -> Int { max(1, Int((Double(w) * aspect).rounded(.toNearestOrEven))) }
        var low = 1, high = size.width
        while low + 1 < high {
            let mid = (low + high) / 2
            if fits(mid, height(mid)) { low = mid } else { high = mid }
        }
        return PixelSize(width: low, height: height(low))
    }
}

/// Converts between pixels of the screenshot the model saw and global points.
public struct CoordinateMapper: Sendable, Equatable {
    public let image: PixelSize
    public let display: DisplayInfo

    public init(image: PixelSize, display: DisplayInfo) { self.image = image; self.display = display }

    /// Returns nil for points outside the screenshot. A wrong point must never be silently clamped into a click.
    public func toGlobal(_ p: CGPoint) -> CGPoint? {
        guard p.x.isFinite, p.y.isFinite, p.x >= 0, p.y >= 0,
              p.x <= CGFloat(image.width), p.y <= CGFloat(image.height) else { return nil }
        let x = display.frame.minX + p.x * display.frame.width / CGFloat(image.width)
        let y = display.frame.minY + p.y * display.frame.height / CGFloat(image.height)
        return CGPoint(x: min(x, display.frame.maxX - 1), y: min(y, display.frame.maxY - 1))
    }

    public func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: ((p.x - display.frame.minX) * CGFloat(image.width) / display.frame.width).rounded(),
                y: ((p.y - display.frame.minY) * CGFloat(image.height) / display.frame.height).rounded())
    }

    public func toGlobal(_ r: CGRect) -> CGRect? {
        guard let a = toGlobal(r.origin), let b = toGlobal(CGPoint(x: r.maxX, y: r.maxY)) else { return nil }
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
}
