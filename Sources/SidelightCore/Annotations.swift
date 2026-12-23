import CoreGraphics
import Foundation

public struct Annotation: Sendable, Equatable, Identifiable {
    public enum Shape: Sendable, Equatable {
        case label(CGPoint, String)
        case stroke([CGPoint])
        case box(CGRect)
    }
    public let id: String
    public let displayID: UInt32
    /// Global points.
    public let shape: Shape
    public let color: InkColor

    public init(id: String, displayID: UInt32, shape: Shape, color: InkColor) {
        self.id = id; self.displayID = displayID; self.shape = shape; self.color = color
    }

    func touches(_ region: CGRect) -> Bool {
        switch shape {
        case .label(let p, _): region.contains(p)
        case .stroke(let points): points.contains(where: region.contains)
        case .box(let r): region.intersects(r)
        }
    }
}

/// Holds what is drawn on screen. The surface only renders; ids, limits and erasing live here.
@MainActor public final class AnnotationBoard {
    public static let limit = 60
    public private(set) var items: [Annotation] = []
    private let surface: any AnnotationSurface
    private var serial = 0

    public init(surface: any AnnotationSurface) { self.surface = surface }

    @discardableResult
    public func add(_ shape: Annotation.Shape, color: InkColor, displayID: UInt32) -> String {
        serial += 1
        let id = "d\(serial)"
        items.append(Annotation(id: id, displayID: displayID, shape: shape, color: color))
        if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
        surface.render(items)
        return id
    }

    /// Returns how many drawings were removed. Regions only affect the display they were given for.
    @discardableResult
    public func erase(_ target: EraseTarget, displayID: UInt32? = nil) -> Int {
        let before = items.count
        switch target {
        case .all: items.removeAll()
        case .ids(let ids): items.removeAll { ids.contains($0.id) }
        case .region(let r): items.removeAll { (displayID == nil || $0.displayID == displayID) && $0.touches(r) }
        }
        if items.count != before { surface.render(items) }
        return before - items.count
    }
}
