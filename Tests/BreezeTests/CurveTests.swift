import BreezeCore
import XCTest

/// The smooth line of the graphs passes through every sample and never swings past its neighbours.
final class CurveTests: XCTestCase {
    private func value(_ s: MonotoneCurve.Segment, from p: MonotoneCurve.Point, at t: Double) -> Double {
        let u = 1 - t
        return u * u * u * p.y + 3 * u * u * t * s.control1.y + 3 * u * t * t * s.control2.y + t * t * t * s.end.y
    }

    func testThroughEveryPointWithoutOvershoot() {
        let ys: [Double] = [40, 40, 41, 55, 56, 56, 48, 47.5, 70, 70, 69, 40]
        let points = ys.enumerated().map { MonotoneCurve.Point(Double($0.offset) * 10, $0.element) }
        let segments = MonotoneCurve.segments(points)
        XCTAssertEqual(segments.count, points.count - 1)
        for (i, segment) in segments.enumerated() {
            XCTAssertEqual(segment.end, points[i + 1])
            let low = min(points[i].y, points[i + 1].y), high = max(points[i].y, points[i + 1].y)
            for step in 0 ... 20 {
                let y = value(segment, from: points[i], at: Double(step) / 20)
                XCTAssertGreaterThanOrEqual(y, low - 1e-9, "segment \(i)")
                XCTAssertLessThanOrEqual(y, high + 1e-9, "segment \(i)")
            }
        }
    }

    func testFlatStaysFlatAndShortInputs() {
        XCTAssertEqual(MonotoneCurve.segments([]), [])
        XCTAssertEqual(MonotoneCurve.segments([.init(0, 1)]), [])
        let flat = MonotoneCurve.segments([.init(0, 50), .init(1, 50), .init(2, 50)])
        XCTAssertTrue(flat.allSatisfy { $0.control1.y == 50 && $0.control2.y == 50 })
    }
}
