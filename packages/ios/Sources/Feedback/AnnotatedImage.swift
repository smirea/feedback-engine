import CoreGraphics

/// Where the image export puts each item's card. Cards go in the column whose path to the target costs
/// least: its length, `rightColumnPenalty` points for the right column, and `crossingPenalty` for each
/// other box or earlier path it crosses, as level with the target as the cards above allow. The
/// watermark sits in the top margin, centered in it, in the outer corner of the environment's column.
/// The environment sits at the top of the right column, and right-column cards start below it. When one
/// column holds the environment and every card with no crossing and no taller image, the image drops
/// the other column and keeps only a margin on that side, and of the two sides it takes the one whose
/// paths are shorter in total. A tall capture is cut half the height that was on screen below the
/// lowest box or card, and never shorter than that height, and `shot` is the part that is drawn.
enum CardLayout {
    static let margin: CGFloat = 24
    static let column: CGFloat = 280
    static let gutter: CGFloat = 36
    static let spacing: CGFloat = 12
    static let badge: CGFloat = 20
    static let padding: CGFloat = 10
    static let rightColumnPenalty: CGFloat = 80
    static let crossingPenalty: CGFloat = 500
    static let watermark: CGFloat = 13

    struct Card: Equatable {
        var isLeft: Bool
        var origin: CGPoint
    }

    struct Layout: Equatable {
        let shot: CGRect
        let cards: [Card]
        /// Target frame each card connects to in image coordinates (the chosen badge rect for pure drawings).
        let anchors: [CGRect]
        let environment: CGPoint
        /// The top-left of a column-wide strip `watermark` tall, aligned to its left or right edge.
        let watermark: Card
        let size: CGSize
    }

    struct Curve: Equatable {
        let start, control1, control2, end: CGPoint
    }

    private enum Columns { case both, left, right }

    static let cropNear: CGFloat = 0.2
    static let cropFar: CGFloat = 1
    static let cropMinimum: CGFloat = 480

    /// The columns of a capture the image export shows. Each box first grows to the widest node
    /// around it that is at most half the screen wide and no wider than the boxes' span with
    /// `cropFar` of it on both sides, so the component a box sits in is shown whole. The grown span
    /// then keeps at least `cropNear` of its width beside it on each side, and at most `cropFar`,
    /// but never under `cropMinimum` points wide, so a phone screen is always shown whole. A side
    /// whose margin is cut short by the screen's edge gives the rest to the other side. Each edge
    /// goes where it splits the fewest nodes that are not as wide as the whole span, and of those
    /// the nearest the span, so an edge moves out only to show a node whole. Only nodes that start
    /// above where the shot may be cut count.
    static func crop(marked: [CGRect], nodes: [CGRect], screen: CGSize, viewport: CGFloat) -> (x: CGFloat, width: CGFloat) {
        guard let markLeft = marked.map(\.minX).min(), let markRight = marked.map(\.maxX).max(), screen.width > cropMinimum else {
            return (0, screen.width)
        }
        func margins(_ span: CGFloat) -> (least: CGFloat, most: CGFloat) {
            let least = max(span * cropNear, (cropMinimum - span) / 2)
            return (least, max(span * cropFar, least * 2))
        }
        let bottom = max(viewport, (marked.map(\.maxY).max() ?? 0) + viewport / 2)
        let shown = nodes.filter { $0.minY < bottom && $0.width > 0 && $0.height > 0 }
        let marks = markRight - markLeft
        let widest = min(screen.width / 2, marks + margins(marks).most * 2)
        let grown = marked.map { mark in
            shown.filter {
                $0.width <= widest && $0.minX <= mark.minX + 0.5 && $0.minY <= mark.minY + 0.5
                    && $0.maxX >= mark.maxX - 0.5 && $0.maxY >= mark.maxY - 0.5
            }.reduce(mark) { chosen, frame in frame.width > chosen.width ? frame : chosen }
        }
        let left = grown.map(\.minX).min()!, right = grown.map(\.maxX).max()!
        let (least, most) = margins(right - left)
        let splitting = shown.filter { $0.minX > left + 0.5 || $0.maxX < right - 0.5 }
        func crossed(_ x: CGFloat) -> Int { splitting.filter { $0.minX < x - 0.5 && $0.maxX > x + 0.5 }.count }
        func best(_ candidates: [CGFloat], outward: CGFloat) -> CGFloat {
            candidates.dropFirst().reduce(candidates[0]) { chosen, x in
                let difference = crossed(x) - crossed(chosen)
                return difference < 0 || (difference == 0 && (chosen - x) * outward > 0) ? x : chosen
            }
        }
        let leftExtra = max(0, least - (screen.width - right))
        let rightExtra = max(0, least - left)

        let leftNear = left - least - leftExtra
        let leftFar = max(0, left - most - leftExtra)
        let start = leftNear <= 0 ? 0 : best(
            [leftNear] + (leftFar == 0 ? [0] : []) + shown.map(\.minX).filter { $0 >= leftFar && $0 < leftNear }, outward: -1
        )
        let rightNear = right + least + rightExtra
        let rightFar = min(screen.width, right + most + rightExtra)
        let end = rightNear >= screen.width ? screen.width : best(
            [rightNear] + (rightFar == screen.width ? [screen.width] : []) + shown.map(\.maxX).filter { $0 > rightNear && $0 <= rightFar }, outward: 1
        )
        return (start, end - start)
    }

    /// `references` are the referenced nodes' boxes, and `referenceDrawings` the strokes of each
    /// drawing reference, which curves avoid as they avoid other items' drawings. `targets`,
    /// `references`, `extents`, `drawings`, and `referenceDrawings` are in the capture; the layout's
    /// frames are in the image. `extents` only feed the bottom cut and never act as connector obstacles.
    static func place(
        targets: [CGRect], heights: [CGFloat], screen: CGSize, environmentHeight: CGFloat, viewport: CGFloat,
        references: [CGRect] = [], extents: [CGRect] = [], drawings: [[Stroke]?] = [], referenceDrawings: [[Stroke]] = []
    ) -> Layout {
        let build = { (columns: Columns) in
            arrange(
                columns, targets: targets, heights: heights, screen: screen, environmentHeight: environmentHeight,
                viewport: viewport, references: references, extents: extents, drawings: drawings, referenceDrawings: referenceDrawings
            )
        }
        let both = build(.both)
        let single = [build(.left), build(.right)]
            .filter { $0.crossings == 0 && $0.layout.size.height <= both.layout.size.height }
            .reduce(nil as Arrangement?) { chosen, option in
                if let chosen, chosen.cost <= option.cost { return chosen }
                return option
            }
        return (single ?? both).layout
    }

    /// An S curve from the card's badge to the nearest side of the target, at the badge's height
    /// when the target spans it. It leaves the card and meets the target level.
    static func connector(_ card: Card, to target: CGRect) -> Curve {
        let start = CGPoint(x: card.isLeft ? card.origin.x + column : card.origin.x, y: card.origin.y + padding + badge / 2)
        let end = CGPoint(x: card.isLeft ? target.minX : target.maxX, y: min(max(start.y, target.minY + 2), target.maxY - 2))
        let bend = (end.x - start.x) / 2
        return Curve(start: start, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y), end: end)
    }

    private struct Arrangement {
        let layout: Layout
        let cost: CGFloat
        let crossings: Int
    }

    private struct StrokeObstacle {
        let strokes: [Stroke]
        let bounds: CGRect
    }

    private static func arrange(
        _ columns: Columns, targets: [CGRect], heights: [CGFloat], screen: CGSize, environmentHeight: CGFloat,
        viewport: CGFloat, references: [CGRect], extents: [CGRect], drawings: [[Stroke]?], referenceDrawings: [[Stroke]]
    ) -> Arrangement {
        var shot = CGRect(x: columns == .right ? margin : margin + column + gutter, y: margin, width: screen.width, height: screen.height)
        let rightX = shot.maxX + gutter
        let moved = targets.map { $0.offsetBy(dx: shot.minX, dy: shot.minY) }
        func moveStrokes(_ strokes: [Stroke]) -> [Stroke] {
            strokes.map { stroke in stroke.map { StrokePoint(x: $0.x + shot.minX, y: $0.y + shot.minY) } }
        }
        let movedDrawings: [[Stroke]?] = targets.indices.map { index in
            guard index < drawings.count, let strokes = drawings[index], !strokes.isEmpty else { return nil }
            return moveStrokes(strokes)
        }
        let referenceObstacles: [StrokeObstacle] = referenceDrawings.compactMap { strokes in
            let moved = moveStrokes(strokes)
            return Strokes.bounds(of: moved).map { StrokeObstacle(strokes: moved, bounds: $0) }
        }
        let drawingBounds = movedDrawings.map { $0.flatMap { Strokes.bounds(of: $0) } }
        let drawingObstacles: [StrokeObstacle?] = movedDrawings.indices.map { index in
            guard let strokes = movedDrawings[index], let bounds = drawingBounds[index] else { return nil }
            return StrokeObstacle(strokes: strokes, bounds: bounds)
        }
        var activeBoxes = moved.indices.compactMap { movedDrawings[$0] == nil ? moved[$0] : nil }
            + references.map { $0.offsetBy(dx: shot.minX, dy: shot.minY) }
        func midY(_ index: Int) -> CGFloat {
            drawingBounds[index]?.midY ?? moved[index].midY
        }
        var cards = moved.map { _ in Card(isLeft: true, origin: .zero) }
        var anchors = moved
        var paths: [[CGPoint]] = []
        let environment = CGPoint(x: columns == .left ? margin : rightX, y: margin)
        let underEnvironment = margin + environmentHeight + spacing * 2
        var nextLeft = columns == .left ? underEnvironment : margin, nextRight = underEnvironment
        var cost: CGFloat = 0, crossed = 0
        for index in moved.indices.sorted(by: { (midY($0), $0) < (midY($1), $1) }) {
            let strokes = movedDrawings[index]
            let bounds = drawingBounds[index]
            let otherStrokes = drawingObstacles.enumerated().compactMap { i, obstacle in i != index ? obstacle : nil } + referenceObstacles
            func desiredFor(_ isLeft: Bool) -> CGFloat {
                if let strokes, let bounds, let facing = Strokes.extremePoint(on: strokes, isLeft: isLeft, preferredY: bounds.midY) {
                    return max(facing.y - heights[index] / 2, margin)
                }
                return max(midY(index) - heights[index] / 2, margin)
            }
            var options: [Card] = []
            if columns != .right { options.append(Card(isLeft: true, origin: CGPoint(x: margin, y: max(desiredFor(true), nextLeft)))) }
            if columns != .left { options.append(Card(isLeft: false, origin: CGPoint(x: rightX, y: max(desiredFor(false), nextRight)))) }
            let scored = options.map { initialCard -> (card: Card, anchor: CGRect, path: [CGPoint], count: Int, cost: CGFloat) in
                var card = initialCard
                let penalty = columns == .both && !card.isLeft ? rightColumnPenalty : 0
                if let strokes, let bounds {
                    var picked = pickDrawingAnchor(card, strokes: strokes, drawingBounds: bounds, shotBounds: shot, boxes: activeBoxes, earlier: paths, otherStrokes: otherStrokes)
                    let minY = card.isLeft ? nextLeft : nextRight
                    let alignedY = max(picked.anchor.midY - heights[index] / 2, margin, minY)
                    if abs(alignedY - card.origin.y) > 1 {
                        let alignedCard = Card(isLeft: card.isLeft, origin: CGPoint(x: card.origin.x, y: alignedY))
                        let aligned = pickDrawingAnchor(alignedCard, strokes: strokes, drawingBounds: bounds, shotBounds: shot, boxes: activeBoxes, earlier: paths, otherStrokes: otherStrokes)
                        if aligned.score < picked.score {
                            card = alignedCard
                            picked = aligned
                        }
                    }
                    return (card: card, anchor: picked.anchor, path: picked.path, count: picked.count, cost: picked.score + penalty)
                }
                let target = moved[index]
                let curve = connector(card, to: target)
                let path = polyline(curve)
                let count = crossings(path, target: target, boxes: activeBoxes, earlier: paths, otherStrokes: otherStrokes)
                let length = hypot(curve.end.x - curve.start.x, curve.end.y - curve.start.y)
                return (card: card, anchor: target, path: path, count: count, cost: length + penalty + CGFloat(count) * crossingPenalty)
            }
            let best = scored.dropFirst().reduce(scored[0]) { chosen, option in option.cost <= chosen.cost ? option : chosen }
            cards[index] = best.card
            anchors[index] = best.anchor
            if strokes != nil { activeBoxes.append(best.anchor) }
            paths.append(best.path)
            cost += best.cost
            crossed += best.count
            if best.card.isLeft { nextLeft = best.card.origin.y + heights[index] + spacing } else { nextRight = best.card.origin.y + heights[index] + spacing }
        }

        let bottoms = anchors.map { $0.maxY - shot.minY } + (references + extents).map(\.maxY) + cards.indices.map { cards[$0].origin.y + heights[$0] - shot.minY }
        let lowest = max(0, bottoms.max() ?? 0)
        shot.size.height = min(screen.height, max(viewport, lowest + viewport / 2))
        let layout = Layout(
            shot: shot, cards: cards, anchors: anchors, environment: environment,
            watermark: Card(isLeft: columns == .left, origin: CGPoint(x: environment.x, y: (margin - watermark) / 2)),
            size: CGSize(
                width: columns == .left ? shot.maxX + margin : rightX + column + margin,
                height: max(shot.maxY, nextLeft - spacing, nextRight - spacing) + margin
            )
        )
        return Arrangement(layout: layout, cost: cost, crossings: crossed)
    }

    private static func pickDrawingAnchor(
        _ card: Card, strokes: [Stroke], drawingBounds: CGRect, shotBounds: CGRect, boxes: [CGRect], earlier: [[CGPoint]], otherStrokes: [StrokeObstacle]
    ) -> (anchor: CGRect, path: [CGPoint], count: Int, length: CGFloat, score: CGFloat) {
        let start = CGPoint(x: card.isLeft ? card.origin.x + column : card.origin.x, y: card.origin.y + padding + badge / 2)
        let adjustedStart = CGPoint(x: start.x + (card.isLeft ? badge / 2 : -badge / 2), y: start.y)
        let nonEnclosing = boxes.filter { !encloses($0, drawingBounds) }
        func evaluate(_ point: CGPoint) -> (anchor: CGRect, path: [CGPoint], count: Int, length: CGFloat, score: CGFloat) {
            let anchor = Strokes.badgeRect(at: point, within: shotBounds, badgeSize: badge)
            let curve = connector(card, to: anchor)
            let path = polyline(curve)
            let count = crossings(path, target: anchor, boxes: boxes, earlier: earlier, otherStrokes: otherStrokes)
                + nonEnclosing.filter { overlaps(anchor, $0) }.count
            let length = hypot(curve.end.x - curve.start.x, curve.end.y - curve.start.y)
            return (anchor, path, count, length, length + CGFloat(count) * crossingPenalty)
        }
        let nearest = Strokes.nearestPoint(on: strokes, to: adjustedStart)!
        let first = evaluate(nearest)
        if first.count == 0 { return first }

        var best = first
        func consider(_ point: CGPoint) {
            let option = evaluate(point)
            if option.score < best.score || (option.score == best.score && option.length < best.length) {
                best = option
            }
        }
        for stroke in strokes where stroke.count > 1 {
            for index in 1..<stroke.count {
                consider(Strokes.nearestOnSegment(adjustedStart, from: stroke[index - 1], to: stroke[index]))
            }
        }
        for sample in Strokes.samplePoints(on: strokes) { consider(sample) }
        return best
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && a.maxX > b.minX && a.minY < b.maxY && a.maxY > b.minY
    }

    private static func encloses(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.minX <= inner.minX + 0.5 && outer.minY <= inner.minY + 0.5
            && outer.maxX >= inner.maxX - 0.5 && outer.maxY >= inner.maxY - 0.5
    }

    private static let samples = 16

    private static func polyline(_ curve: Curve) -> [CGPoint] {
        (0...samples).map { step in
            let t = CGFloat(step) / CGFloat(samples)
            let u = 1 - t
            func at(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
            }
            return CGPoint(
                x: at(curve.start.x, curve.control1.x, curve.control2.x, curve.end.x),
                y: at(curve.start.y, curve.control1.y, curve.control2.y, curve.end.y)
            )
        }
    }

    /// Boxes and other drawings' strokes the path passes through, other than its target and the
    /// boxes/drawings around it, plus the earlier paths it crosses.
    private static func crossings(
        _ path: [CGPoint], target: CGRect, boxes: [CGRect], earlier: [[CGPoint]], otherStrokes: [StrokeObstacle] = []
    ) -> Int {
        let end = path[path.count - 1]
        let pairs = zip(path, path.dropFirst()).map { ($0, $1) }
        let box = boxes.filter { box in
            !contains(box, end) && box != target && pairs.contains { segment($0.0, $0.1, crosses: box) }
        }.count
        let strokes = otherStrokes.filter { obstacle in
            !contains(obstacle.bounds, end)
                && pairs.contains { segment($0.0, $0.1, crosses: obstacle.bounds) }
                && obstacle.strokes.contains { stroke in
                    zip(stroke, stroke.dropFirst()).contains { c, d in
                        let p0 = CGPoint(x: c.x, y: c.y), p1 = CGPoint(x: d.x, y: d.y)
                        return pairs.contains { segmentsCross($0.0, $0.1, p0, p1) }
                    }
                }
        }.count
        let lines = earlier.filter { other in
            zip(other, other.dropFirst()).contains { c, d in pairs.contains { segmentsCross($0.0, $0.1, c, d) } }
        }.count
        return box + strokes + lines
    }

    private static func contains(_ box: CGRect, _ point: CGPoint) -> Bool {
        point.x >= box.minX && point.x <= box.maxX && point.y >= box.minY && point.y <= box.maxY
    }

    private static func segment(_ a: CGPoint, _ b: CGPoint, crosses box: CGRect) -> Bool {
        var low: CGFloat = 0, high: CGFloat = 1
        let dx = b.x - a.x, dy = b.y - a.y
        for (direction, distance) in [(-dx, a.x - box.minX), (dx, box.maxX - a.x), (-dy, a.y - box.minY), (dy, box.maxY - a.y)] {
            if direction == 0 {
                if distance < 0 { return false }
                continue
            }
            let t = distance / direction
            if direction < 0 { low = max(low, t) } else { high = min(high, t) }
            if low > high { return false }
        }
        return true
    }

    private static func turn(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Int {
        let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        return cross > 0 ? 1 : cross < 0 ? -1 : 0
    }

    private static func segmentsCross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        turn(a, b, c) * turn(a, b, d) < 0 && turn(c, d, a) * turn(c, d, b) < 0
    }
}

#if canImport(UIKit)
import UIKit

/// The image export: the screenshot with numbered boxes, each item's text and code location in a
/// card beside it, a tagged box for each referenced node, and the capture's environment, so the
/// one file is enough on its own.
enum AnnotatedImage {
    private static let column = CardLayout.column
    private static let badge = CardLayout.badge
    private static let padding = CardLayout.padding
    /// Keeps a tall full-length capture shareable: about 160 MB of pixels at most.
    private static let pixelBudget: CGFloat = 40_000_000

    private static let secondary = UIColor(white: 0.42, alpha: 1)
    private static let primary = UIColor(white: 0.08, alpha: 1)
    private static let repository = "github.com/smirea/feedback-engine"
    private static let stroke: CGFloat = 1.5

    /// The image export, drawn and encoded off the main thread: encoding a full-length capture took
    /// over a second, which froze the app while the Share menu waited for it.
    static func encoded(_ capture: Capture, _ annotations: Annotations, as encoding: ImageEncoding) async -> Data {
        await Task.detached(priority: .userInitiated) {
            let image = render(capture, annotations)
            return switch encoding {
            case .png: image.pngData() ?? Data()
            case .jpeg(let compression): image.jpegData(compressionQuality: compression.quality) ?? Data()
            }
        }.value
    }

    static func render(_ capture: Capture, _ annotations: Annotations) -> UIImage {
        let environment = environmentText(capture, annotations)
        let environmentHeight = measure(environment, width: column)
        var screenNotes = 0
        let cards = annotations.items.map { item in
            let node = capture.nodes[item.target]
            let text = NSMutableAttributedString()
            for segment in annotations.segments(item.text) {
                if let reference = segment.reference {
                    let color = Palette.uiColor(reference.number - 1)
                    text.append(NSAttributedString(string: "\u{00A0}\(segment.text)\u{00A0}", attributes: [
                        .font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white, .backgroundColor: color,
                    ]))
                } else {
                    text.append(NSAttributedString(string: segment.text, attributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: primary]))
                }
            }
            let footer = NSMutableAttributedString(string: node.title, attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: primary,
            ])
            if let source = capture.nearestComponent(from: item.target)?.source {
                footer.append(NSAttributedString(string: "\n" + source.description, attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: primary,
                ]))
            }
            let body = max(measure(text, width: textWidth), badge) + padding * 2
            let footerHeight = measure(footer, width: column - padding * 2) + footerPadding * 2
            let color = Palette.uiColor(item.number - 1)
            let bounds = Strokes.bounds(of: item.strokes)
            let pureDrawing = item.target == 0 && !item.strokes.isEmpty
            let screenNoteIndex: Int
            if item.target == 0 && !pureDrawing {
                screenNoteIndex = screenNotes
                screenNotes += 1
            } else {
                screenNoteIndex = -1
            }
            return (
                number: item.number, color: color, text: text, footer: footer,
                body: body, height: body + footerHeight, target: item.target,
                strokes: item.strokes, bounds: bounds, pureDrawing: pureDrawing, screenNoteIndex: screenNoteIndex
            )
        }
        var markedFrames: [CGRect] = []
        for card in cards {
            if !card.pureDrawing { markedFrames.append(capture.nodes[card.target].frame) }
            if let bounds = card.bounds { markedFrames.append(bounds) }
        }
        let nodeReferences = annotations.used.filter(\.strokes.isEmpty)
        let drawingReferences = annotations.used.compactMap { reference in
            Strokes.bounds(of: reference.strokes).map { (reference: reference, bounds: $0, color: Palette.uiColor(reference.number - 1)) }
        }
        markedFrames += nodeReferences.map { capture.nodes[$0.target].frame } + drawingReferences.map(\.bounds)
        let columns = CardLayout.crop(
            marked: markedFrames,
            nodes: capture.nodes.dropFirst().map(\.frame), screen: capture.screen, viewport: capture.visible.height
        )
        func croppedFrame(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -columns.x, dy: 0) }
        func cropped(_ target: Int) -> CGRect { croppedFrame(capture.nodes[target].frame) }
        let croppedScreen = CGRect(x: 0, y: 0, width: columns.width, height: capture.screen.height)
        func shiftedStrokes(_ strokes: [Stroke]) -> [Stroke] {
            strokes.map { stroke in stroke.map { StrokePoint(x: $0.x - columns.x, y: $0.y) } }
        }
        let anchors = cards.map { card in
            if card.pureDrawing {
                return Strokes.badgeRect(of: shiftedStrokes(card.strokes), within: croppedScreen, badgeSize: badge)!
            }
            if card.screenNoteIndex > 0 {
                return Strokes.screenNoteBadgeRect(index: card.screenNoteIndex, within: croppedScreen, badgeSize: badge)
            }
            return cropped(card.target)
        }
        let extents = cards.compactMap { $0.bounds.map(croppedFrame) } + drawingReferences.map { croppedFrame($0.bounds) }
        let drawings: [[Stroke]?] = cards.map { $0.pureDrawing ? shiftedStrokes($0.strokes) : nil }
        let layout = CardLayout.place(
            targets: anchors, heights: cards.map(\.height),
            screen: CGSize(width: columns.width, height: capture.screen.height), environmentHeight: environmentHeight,
            viewport: capture.visible.height, references: nodeReferences.map { cropped($0.target) },
            extents: extents, drawings: drawings, referenceDrawings: drawingReferences.map { shiftedStrokes($0.reference.strokes) }
        )
        let shot = layout.shot
        let size = layout.size

        let format = UIGraphicsImageRendererFormat()
        format.scale = min(capture.scale, (pixelBudget / (size.width * size.height)).squareRoot())
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let frame = UIBezierPath(roundedRect: shot, cornerRadius: 12)
            context.cgContext.saveGState()
            frame.addClip()
            UIImage(cgImage: capture.image, scale: capture.scale, orientation: .up).draw(in: CGRect(origin: CGPoint(x: shot.minX - columns.x, y: shot.minY), size: capture.screen))
            context.cgContext.restoreGState()
            UIColor(white: 0.8, alpha: 1).setStroke()
            frame.lineWidth = 1
            frame.stroke()

            let flagged = Set(annotations.items.filter { $0.target > 0 }.map(\.target))
            for (card, target) in zip(cards, layout.anchors) where !card.pureDrawing && card.screenNoteIndex <= 0 {
                let box = UIBezierPath(roundedRect: target.insetBy(dx: -1, dy: -1), cornerRadius: 4)
                box.lineWidth = stroke
                box.setLineDash([6, 4], count: 2, phase: 0)
                card.color.withAlphaComponent(0.9).setStroke()
                box.stroke()
            }
            for reference in nodeReferences where !flagged.contains(reference.target) {
                let color = Palette.uiColor(reference.number - 1)
                let target = cropped(reference.target).offsetBy(dx: shot.minX, dy: shot.minY)
                let box = UIBezierPath(roundedRect: target.insetBy(dx: -1, dy: -1), cornerRadius: 4)
                box.lineWidth = stroke
                box.setLineDash([6, 4], count: 2, phase: 0)
                color.withAlphaComponent(0.9).setStroke()
                box.stroke()
            }

            // Draw freehand strokes above dashed boxes and below badges, clipped to the screenshot.
            context.cgContext.saveGState()
            frame.addClip()
            let strokeOffset = CGPoint(x: shot.minX - columns.x, y: shot.minY)
            for card in cards where !card.strokes.isEmpty {
                drawStrokes(card.strokes, offset: strokeOffset, color: card.color, in: context.cgContext)
            }
            for drawing in drawingReferences {
                drawStrokes(drawing.reference.strokes, offset: strokeOffset, color: drawing.color, in: context.cgContext)
            }
            context.cgContext.restoreGState()

            for ((card, target), placement) in zip(zip(cards, layout.anchors), layout.cards) {
                let curve = CardLayout.connector(placement, to: target)
                let end = curve.end
                let line = UIBezierPath()
                line.move(to: curve.start)
                line.addCurve(to: end, controlPoint1: curve.control1, controlPoint2: curve.control2)
                line.lineWidth = stroke
                card.color.withAlphaComponent(0.6).setStroke()
                line.stroke()

                let badgeAnchored = card.pureDrawing || card.screenNoteIndex > 0
                if !badgeAnchored { drawDot(end, color: card.color) }
                let corner = badgeAnchored
                    ? CGPoint(x: target.midX, y: target.midY)
                    : CGPoint(
                        x: min(max(target.minX, shot.minX + badge / 2 + 2), shot.maxX - badge / 2 - 2),
                        y: min(max(target.minY, shot.minY + badge / 2 + 2), shot.maxY - badge / 2 - 2)
                    )
                drawBadge(card.number, color: card.color, center: corner)
                if badgeAnchored { drawDot(end, color: card.color) }
            }

            for reference in nodeReferences {
                let target = cropped(reference.target).offsetBy(dx: shot.minX, dy: shot.minY)
                drawTag(reference.tag, color: Palette.uiColor(reference.number - 1), corner: CGPoint(x: target.maxX, y: target.minY), within: shot)
            }
            for drawing in drawingReferences {
                let bounds = croppedFrame(drawing.bounds).offsetBy(dx: shot.minX, dy: shot.minY)
                drawTag(drawing.reference.tag, color: drawing.color, corner: CGPoint(x: bounds.maxX, y: bounds.minY), within: shot)
            }

            for ((card, target), placement) in zip(zip(cards, layout.anchors), layout.cards) {
                let rect = CGRect(origin: placement.origin, size: CGSize(width: column, height: card.height))
                let background = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                let border = tint(card.color)
                UIColor.white.setFill()
                background.fill()
                context.cgContext.saveGState()
                background.addClip()
                border.setFill()
                context.fill(CGRect(x: rect.minX, y: rect.minY + card.body, width: column, height: card.height - card.body))
                context.cgContext.restoreGState()
                border.setStroke()
                background.lineWidth = 1
                background.stroke()
                drawBadge(card.number, color: card.color, center: CGPoint(x: rect.minX + padding + badge / 2, y: rect.minY + padding + badge / 2))
                card.text.draw(
                    with: CGRect(x: rect.minX + padding * 2 + badge, y: rect.minY + padding, width: textWidth, height: card.body - padding * 2),
                    options: [.usesLineFragmentOrigin], context: nil
                )
                card.footer.draw(
                    with: CGRect(x: rect.minX + padding, y: rect.minY + card.body + footerPadding, width: column - padding * 2, height: card.height - card.body - footerPadding * 2),
                    options: [.usesLineFragmentOrigin], context: nil
                )
                drawDot(CardLayout.connector(placement, to: target).start, color: card.color)
            }

            environment.draw(with: CGRect(origin: layout.environment, size: CGSize(width: column, height: environmentHeight)), options: [.usesLineFragmentOrigin], context: nil)
            drawWatermark(layout.watermark)
        }
    }

    private static func drawStrokes(_ strokes: [Stroke], offset: CGPoint, color: UIColor, in context: CGContext) {
        let paths = strokes.compactMap { Strokes.cgPath($0, offset: offset) }
        guard !paths.isEmpty else { return }
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(Strokes.casingWidth)
        context.setStrokeColor(UIColor.white.withAlphaComponent(Strokes.casingAlpha).cgColor)
        for path in paths {
            context.addPath(path)
            context.strokePath()
        }
        context.setLineWidth(Strokes.width)
        context.setStrokeColor(color.cgColor)
        for path in paths {
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// GitHub's mark and the repository, faint, against the strip's left or right edge.
    private static func drawWatermark(_ anchor: CardLayout.Card) {
        let side = CardLayout.watermark
        let color = secondary.withAlphaComponent(0.5)
        let label = NSAttributedString(string: repository, attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: color])
        let size = label.size()
        let width = side + 6 + size.width
        let x = anchor.isLeft ? anchor.origin.x : anchor.origin.x + column - width
        let mark = GitHubIcon.outline
        mark.apply(CGAffineTransform(scaleX: side / 16, y: side / 16).concatenating(CGAffineTransform(translationX: x, y: anchor.origin.y)))
        color.setFill()
        mark.fill()
        label.draw(at: CGPoint(x: x + side + 6, y: anchor.origin.y + (side - size.height) / 2))
    }

    private static func drawDot(_ center: CGPoint, color: UIColor) {
        color.setFill()
        UIBezierPath(ovalIn: CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5)).fill()
    }

    private static var textWidth: CGFloat { column - padding * 3 - badge }
    private static let footerPadding: CGFloat = 6

    /// The card's border and its footer's fill: the item's color at 45% over white, opaque so the
    /// two match exactly.
    private static func tint(_ color: UIColor) -> UIColor {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return UIColor(red: red * 0.45 + 0.55, green: green * 0.45 + 0.55, blue: blue * 0.45 + 0.55, alpha: 1)
    }

    /// The app's name, then one `Name: value` line per entry, then under a References header one
    /// `@N file:line title` line per reference that has no card of its own.
    private static func environmentText(_ capture: Capture, _ annotations: Annotations) -> NSAttributedString {
        let title = NSMutableParagraphStyle()
        title.paragraphSpacing = 8
        let entry = NSMutableParagraphStyle()
        entry.paragraphSpacing = 4
        let app = capture.environment.first { $0.name == "App" }?.value ?? "App"
        let text = NSMutableAttributedString(string: "Feedback: \(app)", attributes: [
            .font: UIFont.systemFont(ofSize: 16, weight: .bold), .foregroundColor: primary, .paragraphStyle: title,
        ])
        for item in capture.environment where item.name != "App" {
            text.append(NSAttributedString(string: "\n\(item.name): ", attributes: [
                .font: UIFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: secondary, .paragraphStyle: entry,
            ]))
            text.append(NSAttributedString(string: item.value, attributes: [
                .font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: primary, .paragraphStyle: entry,
            ]))
        }
        let flagged = Set(annotations.items.filter { $0.target > 0 }.map(\.target))
        let unflagged = annotations.used.filter { !$0.strokes.isEmpty || !flagged.contains($0.target) }
        if !unflagged.isEmpty {
            let header = NSMutableParagraphStyle()
            header.paragraphSpacingBefore = 6
            header.paragraphSpacing = 4
            text.append(NSAttributedString(string: "\nREFERENCES", attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: secondary, .kern: 0.6, .paragraphStyle: header,
            ]))
        }
        for reference in unflagged {
            text.append(NSAttributedString(string: "\n", attributes: [.font: UIFont.systemFont(ofSize: 12.5), .paragraphStyle: entry]))
            text.append(NSAttributedString(string: "\u{00A0}\(reference.tag)\u{00A0}", attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white,
                .backgroundColor: Palette.uiColor(reference.number - 1), .paragraphStyle: entry,
            ]))
            let isDrawing = !reference.strokes.isEmpty
            if !isDrawing, let source = capture.nearestComponent(from: reference.target)?.source {
                text.append(NSAttributedString(string: " \(source.description)", attributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: primary, .paragraphStyle: entry,
                ]))
            }
            text.append(NSAttributedString(string: " \(isDrawing ? "Drawing" : capture.nodes[reference.target].title)", attributes: [
                .font: UIFont.systemFont(ofSize: 12.5), .foregroundColor: primary, .paragraphStyle: entry,
            ]))
        }
        return text
    }

    private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).height)
    }

    /// A reference's `@N`, in a square centered on the box's top-right corner.
    private static func drawTag(_ tag: String, color: UIColor, corner: CGPoint, within shot: CGRect) {
        let label = NSAttributedString(string: tag, attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white])
        let size = label.size()
        let width = max(size.width + 8, badge)
        let center = CGPoint(
            x: min(max(corner.x, shot.minX + width / 2 + 2), shot.maxX - width / 2 - 2),
            y: min(max(corner.y, shot.minY + badge / 2 + 2), shot.maxY - badge / 2 - 2)
        )
        let rect = CGRect(x: center.x - width / 2, y: center.y - badge / 2, width: width, height: badge)
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 3).fill()
        UIColor.white.setStroke()
        let ring = UIBezierPath(roundedRect: rect, cornerRadius: 3)
        ring.lineWidth = 1.5
        ring.stroke()
        label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    private static func drawBadge(_ number: Int, color: UIColor, center: CGPoint) {
        let circle = CGRect(x: center.x - badge / 2, y: center.y - badge / 2, width: badge, height: badge)
        color.setFill()
        UIBezierPath(ovalIn: circle).fill()
        UIColor.white.setStroke()
        let ring = UIBezierPath(ovalIn: circle)
        ring.lineWidth = 1.5
        ring.stroke()
        let label = NSAttributedString(string: "\(number)", attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white])
        let size = label.size()
        label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }
}
#endif
