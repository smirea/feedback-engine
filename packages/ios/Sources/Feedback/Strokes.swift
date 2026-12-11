import CoreGraphics
import Foundation

struct StrokePoint: Hashable, Sendable {
    let x: CGFloat
    let y: CGFloat

    init(x: CGFloat, y: CGFloat) {
        self.x = x
        self.y = y
    }

    init(_ point: CGPoint) {
        self.x = point.x
        self.y = point.y
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

typealias Stroke = [StrokePoint]

enum StrokeSegment: Equatable, Sendable {
    case line(to: StrokePoint)
    case quad(control: StrokePoint, to: StrokePoint)
}

struct StrokePath: Equatable, Sendable {
    let start: StrokePoint
    let segments: [StrokeSegment]
}

enum Strokes {
    /// Minimum total arc length in capture points; shorter drags are dropped so accidental taps never leave dots.
    static let minLength: CGFloat = 3
    /// Douglas–Peucker tolerance in capture points.
    static let simplifyTolerance: CGFloat = 0.5
    /// Maximum corner-rounding radius in capture points.
    static let cornerRadius: CGFloat = 8
    /// Drawn ink stroke width in capture points.
    static let width: CGFloat = 3
    /// White casing width behind the ink stroke in capture points (1pt wider on each side).
    static let casingWidth: CGFloat = 5
    static let casingAlpha: CGFloat = 0.8

    static func length(_ points: [StrokePoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var total: CGFloat = 0
        for index in 1..<points.count {
            total += hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y)
        }
        return total
    }

    /// Simplifies a raw pointer stroke with Douglas–Peucker and rounds coordinates to 0.1pt.
    /// Returns an empty array when the stroke is shorter than `minLength`.
    static func simplify(_ points: [StrokePoint], epsilon: CGFloat = simplifyTolerance) -> Stroke {
        let cleaned = dedupe(points)
        guard cleaned.count >= 2, length(cleaned) >= minLength else { return [] }
        let simplified = rdp(cleaned, epsilon: epsilon).map {
            StrokePoint(x: roundTenths($0.x), y: roundTenths($0.y))
        }
        let result = dedupe(simplified)
        return result.count >= 2 && length(result) >= minLength ? result : []
    }

    static func simplify(_ points: [CGPoint], epsilon: CGFloat = simplifyTolerance) -> Stroke {
        simplify(points.map(StrokePoint.init), epsilon: epsilon)
    }

    /// Converts a polyline into smooth rounded-corner drawing commands with a capped corner radius `R`.
    /// Segments of at most `2R` get full midpoint smoothing; longer straight runs keep crisp corners.
    static func path(_ points: [StrokePoint], radius: CGFloat = cornerRadius) -> StrokePath? {
        let cleaned = dedupe(points)
        guard cleaned.count >= 2 else { return nil }
        var segments: [StrokeSegment] = []
        for index in 1..<(cleaned.count - 1) {
            let prev = cleaned[index - 1]
            let curr = cleaned[index]
            let next = cleaned[index + 1]
            let d1 = hypot(prev.x - curr.x, prev.y - curr.y)
            let d2 = hypot(next.x - curr.x, next.y - curr.y)
            let r1 = min(d1 / 2, radius)
            let r2 = min(d2 / 2, radius)
            let a = StrokePoint(
                x: curr.x + ((prev.x - curr.x) / d1) * r1,
                y: curr.y + ((prev.y - curr.y) / d1) * r1
            )
            let b = StrokePoint(
                x: curr.x + ((next.x - curr.x) / d2) * r2,
                y: curr.y + ((next.y - curr.y) / d2) * r2
            )
            segments.append(.line(to: a))
            segments.append(.quad(control: curr, to: b))
        }
        segments.append(.line(to: cleaned[cleaned.count - 1]))
        return StrokePath(start: cleaned[0], segments: segments)
    }

    static func cgPath(_ points: [StrokePoint], offset: CGPoint = .zero, scale: CGFloat = 1, radius: CGFloat = cornerRadius) -> CGPath? {
        guard let built = path(points, radius: radius) else { return nil }
        let cg = CGMutablePath()
        cg.move(to: CGPoint(x: built.start.x * scale + offset.x, y: built.start.y * scale + offset.y))
        for segment in built.segments {
            switch segment {
            case .line(let to):
                cg.addLine(to: CGPoint(x: to.x * scale + offset.x, y: to.y * scale + offset.y))
            case .quad(let control, let to):
                cg.addQuadCurve(
                    to: CGPoint(x: to.x * scale + offset.x, y: to.y * scale + offset.y),
                    control: CGPoint(x: control.x * scale + offset.x, y: control.y * scale + offset.y)
                )
            }
        }
        return cg
    }

    /// Formats a stroke as an SVG polyline `points` string (`"x,y x,y …"`), rounded to 0.1pt.
    static func format(_ stroke: Stroke) -> String {
        stroke.map { "\(Report.format(roundTenths($0.x))),\(Report.format(roundTenths($0.y)))" }.joined(separator: " ")
    }

    /// Bounding frame of all points across `strokes`, or `nil` when empty.
    static func bounds(of strokes: [Stroke]) -> CGRect? {
        var minX = CGFloat.infinity
        var minY = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var maxY = -CGFloat.infinity
        for stroke in strokes {
            for point in stroke {
                if point.x < minX { minX = point.x }
                if point.y < minY { minY = point.y }
                if point.x > maxX { maxX = point.x }
                if point.y > maxY { maxY = point.y }
            }
        }
        guard minX.isFinite else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Center of a pure-drawing item's round badge: the first point of its first stroke,
    /// clamped inside `bounds` so the badge never clips past the screenshot edge.
    static func badgeCenter(of strokes: [Stroke], within bounds: CGRect, badgeSize: CGFloat = CardLayout.badge) -> CGPoint? {
        guard let start = strokes.first?.first else { return nil }
        let inset = badgeSize / 2 + 2
        return CGPoint(
            x: clamp(start.x, low: bounds.minX + inset, high: bounds.maxX - inset),
            y: clamp(start.y, low: bounds.minY + inset, high: bounds.maxY - inset)
        )
    }

    /// Square frame of a pure-drawing item's badge, used as its card-layout anchor and obstacle.
    static func badgeRect(of strokes: [Stroke], within bounds: CGRect, badgeSize: CGFloat = CardLayout.badge) -> CGRect? {
        guard let center = badgeCenter(of: strokes, within: bounds, badgeSize: badgeSize) else { return nil }
        return CGRect(x: center.x - badgeSize / 2, y: center.y - badgeSize / 2, width: badgeSize, height: badgeSize)
    }

    /// Badge center for the `index`-th text-only Screen item, stepped right so multiple Screen notes never overlap.
    static func screenNoteBadgeCenter(index: Int, within bounds: CGRect, badgeSize: CGFloat = CardLayout.badge) -> CGPoint {
        let inset = badgeSize / 2 + 2
        let x = bounds.minX + inset + CGFloat(index) * (badgeSize + 4)
        return CGPoint(
            x: clamp(x, low: bounds.minX + inset, high: bounds.maxX - inset),
            y: clamp(bounds.minY + inset, low: bounds.minY + inset, high: bounds.maxY - inset)
        )
    }

    /// Square frame around the `index`-th text-only Screen item's badge.
    static func screenNoteBadgeRect(index: Int, within bounds: CGRect, badgeSize: CGFloat = CardLayout.badge) -> CGRect {
        let center = screenNoteBadgeCenter(index: index, within: bounds, badgeSize: badgeSize)
        return CGRect(x: center.x - badgeSize / 2, y: center.y - badgeSize / 2, width: badgeSize, height: badgeSize)
    }

    /// Closest point on segment `(a, b)` to `point`.
    static func nearestOnSegment(_ point: CGPoint, from a: StrokePoint, to b: StrokePoint) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSq = dx * dx + dy * dy
        if lengthSq == 0 { return a.cgPoint }
        let t = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSq, 0), 1)
        return CGPoint(x: a.x + t * dx, y: a.y + t * dy)
    }

    /// Closest point anywhere along `strokes` to `point`, or `nil` when empty.
    static func nearestPoint(on strokes: [Stroke], to point: CGPoint) -> CGPoint? {
        var best: CGPoint?
        var bestDistSq = CGFloat.infinity
        for stroke in strokes {
            if stroke.count == 1, let only = stroke.first {
                let dx = only.x - point.x
                let dy = only.y - point.y
                let distSq = dx * dx + dy * dy
                if distSq < bestDistSq {
                    bestDistSq = distSq
                    best = only.cgPoint
                }
                continue
            }
            guard stroke.count > 1 else { continue }
            for index in 1..<stroke.count {
                let candidate = nearestOnSegment(point, from: stroke[index - 1], to: stroke[index])
                let dx = candidate.x - point.x
                let dy = candidate.y - point.y
                let distSq = dx * dx + dy * dy
                if distSq < bestDistSq {
                    bestDistSq = distSq
                    best = candidate
                }
            }
        }
        return best
    }

    /// Point on `strokes` furthest toward the left (`isLeft == true`) or right, breaking ties by proximity to `preferredY` then smaller `y`.
    static func extremePoint(on strokes: [Stroke], isLeft: Bool, preferredY: CGFloat) -> CGPoint? {
        var best: StrokePoint?
        for stroke in strokes {
            for point in stroke {
                guard let current = best else {
                    best = point
                    continue
                }
                let betterX = isLeft ? point.x < current.x : point.x > current.x
                if betterX {
                    best = point
                } else if point.x == current.x {
                    let dPoint = abs(point.y - preferredY)
                    let dBest = abs(current.y - preferredY)
                    if dPoint < dBest || (dPoint == dBest && point.y < current.y) { best = point }
                }
            }
        }
        return best?.cgPoint
    }

    /// Candidate points along `strokes` (all vertices plus points spaced every `step` points along long segments).
    static func samplePoints(on strokes: [Stroke], step: CGFloat = 24) -> [CGPoint] {
        var samples: [CGPoint] = []
        for stroke in strokes {
            for index in stroke.indices {
                let curr = stroke[index]
                samples.append(curr.cgPoint)
                if index + 1 < stroke.count {
                    let next = stroke[index + 1]
                    let dist = hypot(next.x - curr.x, next.y - curr.y)
                    if dist > step {
                        let count = Int(floor(dist / step))
                        for k in 1...count {
                            let t = CGFloat(k) / CGFloat(count + 1)
                            samples.append(CGPoint(x: curr.x + (next.x - curr.x) * t, y: curr.y + (next.y - curr.y) * t))
                        }
                    }
                }
            }
        }
        return samples
    }

    /// Clamps a badge center into `bounds` and returns its square badge frame.
    static func badgeRect(at point: CGPoint, within bounds: CGRect, badgeSize: CGFloat = CardLayout.badge) -> CGRect {
        let inset = badgeSize / 2 + 2
        let cx = clamp(point.x, low: bounds.minX + inset, high: bounds.maxX - inset)
        let cy = clamp(point.y, low: bounds.minY + inset, high: bounds.maxY - inset)
        return CGRect(x: cx - badgeSize / 2, y: cy - badgeSize / 2, width: badgeSize, height: badgeSize)
    }

    private static func clamp(_ value: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
        low > high ? (low + high) / 2 : min(max(value, low), high)
    }

    private static func roundTenths(_ value: CGFloat) -> CGFloat {
        let rounded = CGFloat((Double(value) * 10).rounded() / 10)
        return rounded == 0 ? 0 : rounded
    }

    private static func dedupe(_ points: [StrokePoint]) -> [StrokePoint] {
        var result: [StrokePoint] = []
        result.reserveCapacity(points.count)
        for point in points {
            if result.last != point { result.append(point) }
        }
        return result
    }

    private static func perpendicularDistance(_ point: StrokePoint, start: StrokePoint, end: StrokePoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let dist = hypot(dx, dy)
        if dist == 0 { return hypot(point.x - start.x, point.y - start.y) }
        return abs(dx * (start.y - point.y) - (start.x - point.x) * dy) / dist
    }

    private static func rdp(_ points: [StrokePoint], epsilon: CGFloat) -> [StrokePoint] {
        guard points.count > 2 else { return points }
        let first = points[0]
        let last = points[points.count - 1]
        var farthest = 0
        var maxDistance: CGFloat = -1
        for index in 1..<(points.count - 1) {
            let distance = perpendicularDistance(points[index], start: first, end: last)
            if distance > maxDistance {
                maxDistance = distance
                farthest = index
            }
        }
        if maxDistance > epsilon {
            let left = rdp(Array(points[...farthest]), epsilon: epsilon)
            let right = rdp(Array(points[farthest...]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [first, last]
    }
}
