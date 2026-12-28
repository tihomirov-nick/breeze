import Foundation

/// A smooth curve through points that never swings past them: monotone cubic interpolation (Fritsch and Carlson).
/// Between two neighbours it stays within their values, so a graph shows no peak or dip that was not measured.
public enum MonotoneCurve {
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// One cubic Bézier piece from the previous point to `end`.
    public struct Segment: Equatable, Sendable {
        public var control1: Point
        public var control2: Point
        public var end: Point
    }

    /// The pieces through `points` (x strictly increasing); empty for fewer than two points.
    public static func segments(_ points: [Point]) -> [Segment] {
        let n = points.count
        guard n > 1 else { return [] }
        var slopes = (0 ..< n - 1).map { i in
            (points[i + 1].y - points[i].y) / max(points[i + 1].x - points[i].x, .ulpOfOne)
        }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1 ..< n - 1 {
            tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        for i in 0 ..< n - 1 {
            guard slopes[i] != 0 else {
                tangents[i] = 0
                tangents[i + 1] = 0
                continue
            }
            let a = tangents[i] / slopes[i], b = tangents[i + 1] / slopes[i]
            // A tangent against the direction of the step would swing the curve past a point.
            if a < 0 { tangents[i] = 0 }
            if b < 0 { tangents[i + 1] = 0 }
            let length = a * a + b * b
            if length > 9 {
                let t = 3 / length.squareRoot()
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }
        slopes.removeAll()
        return (0 ..< n - 1).map { i in
            let p = points[i], q = points[i + 1], third = (q.x - p.x) / 3
            return Segment(control1: Point(p.x + third, p.y + tangents[i] * third),
                           control2: Point(q.x - third, q.y - tangents[i + 1] * third), end: q)
        }
    }
}
