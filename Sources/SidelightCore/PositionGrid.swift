import Foundation

/// Conversion for models that point at a square grid instead of at pixels.
enum PositionGrid {
    private static let pixelWords = ["pixels of the latest screenshot", "pixels of the most recent full screenshot"]

    /// Rewords instructions and tool descriptions, which otherwise ask for pixels.
    static func reworded(_ text: String, grid: Double) -> String {
        pixelWords.reduce(text) {
            $0.replacingOccurrences(of: $1, with: $1.replacingOccurrences(
                of: "pixels of", with: "a 0 to \(Int(grid)) grid (x left to right, y top to bottom, whatever the picture's shape) over"))
        }
    }

    static func reworded(_ value: JSONValue, grid: Double) -> JSONValue {
        switch value {
        case .string(let s): .string(reworded(s, grid: grid))
        case .array(let a): .array(a.map { reworded($0, grid: grid) })
        case .object(let o): .object(o.mapValues { reworded($0, grid: grid) })
        default: value
        }
    }

    /// Turns every position in a tool call into pixels of a screenshot. Values outside the grid stay outside the
    /// screenshot, so that they are refused later instead of landing somewhere the model did not mean.
    static func pixels(_ input: JSONValue, grid: Double, width: Int, height: Int) -> JSONValue {
        func scaled(_ v: JSONValue) -> JSONValue {
            guard let items = v.arrayValue else { return v }
            return .array(items.enumerated().map { i, item in
                guard let n = item.doubleValue else { return scaled(item) }
                let size = Double(i.isMultiple(of: 2) ? width : height)
                return .number(n == grid ? size - 1 : n / grid * size)
            })
        }
        var result = input
        for key in ["coordinate", "start_coordinate", "region", "points"] {
            if let value = input[key] { result[key] = scaled(value) }
        }
        return result
    }
}
