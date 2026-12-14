import CoreGraphics
import Foundation
import Observation

@MainActor @Observable
final class Session {
    enum Mode: Equatable, Sendable {
        case select
        case draw
    }

    let capture: Capture
    /// The app's own files, made at the moment of the capture, for every export but the image.
    let files: [AppFile]
    private(set) var picked: Node.ID = 0
    /// How far up from the picked node the target sits: 0 is the picked node itself.
    private(set) var level = 0
    var mode: Mode = .select
    /// Explicit id of the item being edited, so multiple Screen-level drawings can be edited individually.
    private var editingID: FeedbackItem.ID?
    /// A new item's text. It survives visits to targets that already have feedback.
    var draft = ""
    /// A new item's strokes. They survive visits to existing items, matching `draft`.
    var draftStrokes: [Stroke] = []
    /// Unsaved changes to the edited item's text, dropped when the edited item changes.
    private var revision: String?
    /// Unsaved changes to the edited item's strokes, dropped when the edited item changes.
    private var strokeRevision: [Stroke]?
    /// A short confirmation the editor shows over the screenshot, such as a finished post.
    var toast: Toast?
    private(set) var annotations = Annotations()
    var items: [FeedbackItem] { annotations.items }
    /// What a tap picks while the text ends in `@`, and how far up from it the reference sits.
    private var referencePick: Node.ID?
    private(set) var referenceLevel = 0
    /// While the text ends in `@`, a drag draws a new drawing reference instead of a tap picking a node.
    private(set) var drawsReference = false
    /// The number of the drawing reference the last strokes went to. It takes more strokes until the text changes.
    private var drawingNumber: Int?
    /// Every item that was in a completed share.
    var shared: Set<FeedbackItem> = []
    /// Closing asks first when it would lose these, or a draft.
    var unshared: [FeedbackItem] { items.filter { !shared.contains($0) } }

    init(capture: Capture, files: [AppFile] = []) {
        self.capture = capture
        self.files = files
    }

    var path: [Node] { capture.path(from: picked) }
    var target: Node { path[min(level, path.count - 1)] }
    var similar: [Node.ID] { target.kind == .screen || isReferencing ? [] : capture.similar(to: target.id) }

    /// The item currently being edited, if any.
    var editing: FeedbackItem? { editingID.flatMap { id in items.first { $0.id == id } } }

    var text: String {
        get { editing.map { revision ?? $0.text } ?? draft }
        set {
            if editing != nil { revision = newValue } else { draft = newValue }
            drawingNumber = nil
            if !isReferencing {
                referencePick = nil
                drawsReference = false
            }
        }
    }

    var strokes: [Stroke] {
        editing.map { strokeRevision ?? $0.strokes } ?? draftStrokes
    }

    /// The drawing reference that takes the next stroke, once its first stroke wrote its token into the text.
    var drawingReference: Reference? {
        drawingNumber.flatMap { number in annotations.references.first { $0.number == number } }
    }

    /// A drag draws a reference: the one being drawn, or a new one while the text ends in `@` and
    /// Draw is picked.
    var isDrawingReference: Bool { drawingNumber != nil || (isReferencing && drawsReference) }

    /// A drag draws, and a tap picks nothing.
    var isDrawing: Bool { isDrawingReference || (mode == .draw && !isReferencing) }

    /// The strokes the undo button takes back from.
    var undoableStrokes: [Stroke] { drawingReference?.strokes ?? strokes }

    /// Palette index of the next stroke.
    var drawColorIndex: Int {
        if let drawingNumber { return drawingNumber - 1 }
        return isDrawingReference ? annotations.nextColorIndex(reserving: editing == nil) : activeColorIndex
    }

    /// Palette index for the currently composed draft or edited item.
    var activeColorIndex: Int {
        editing.map { $0.number - 1 } ?? annotations.draftColorIndex(for: target.id)
    }

    /// Typing `@` at the start of a word makes the next tap pick a node to reference instead of
    /// moving the target. Typing anything else leaves the mode.
    var isReferencing: Bool {
        let text = text
        guard text.last == "@" else { return false }
        return text.dropLast().last.map(\.isWhitespace) ?? true
    }

    var referencePath: [Node] {
        guard isReferencing, let referencePick else { return [] }
        return capture.path(from: referencePick)
    }

    var referenceTarget: Node? {
        let path = referencePath
        return path.isEmpty ? nil : path[min(referenceLevel, path.count - 1)]
    }

    /// The references the items and the text being typed name, so their boxes show while typing.
    var visibleReferences: [Reference] { annotations.references(in: items.map(\.text) + [text]) }

    func colorIndex(of node: Node.ID) -> Int { annotations.colorIndex(of: node) }

    /// What a tap on the screenshot or on an item in the list picks while the text ends in `@`.
    func pickReference(_ node: Node.ID) {
        guard isReferencing else { return }
        drawsReference = false
        referencePick = node
        referenceLevel = 0
    }

    /// While the text ends in `@`, switches between a drag drawing a new reference and a tap picking a node.
    func drawReference(_ draws: Bool) {
        guard isReferencing else { return }
        drawsReference = draws
        referencePick = nil
    }

    /// Stops strokes from going to the drawing reference, so the next one goes where it would without it.
    func finishDrawingReference() {
        drawingNumber = nil
    }

    func stepReference(to level: Int) {
        referenceLevel = level
    }

    /// Replaces the `@` with the reference target's token.
    func insertReference() {
        guard let node = referenceTarget else { return }
        if editing == nil { annotations.reserve() }
        let reference = annotations.reference(node)
        text = String(text.dropLast()) + reference.token + " "
    }

    /// Simplifies and appends a freehand stroke to the drawing reference, the active item, or the
    /// draft. The first stroke after Draw is picked while the text ends in `@` makes a new drawing
    /// reference and writes its token over the `@`. Returns false when the stroke is dropped as too short.
    @discardableResult
    func addStroke(_ rawPoints: [CGPoint]) -> Bool {
        let stroke = Strokes.simplify(rawPoints)
        guard stroke.count >= 2 else { return false }
        if let drawing = drawingReference {
            annotations.redraw(drawing.number, strokes: drawing.strokes + [stroke])
        } else if isReferencing && drawsReference {
            if editing == nil { annotations.reserve() }
            let reference = annotations.drawing(stroke)
            text = String(text.dropLast()) + reference.token + " "
            drawingNumber = reference.number
        } else if editing != nil {
            strokeRevision = strokes + [stroke]
        } else {
            annotations.reserve()
            draftStrokes.append(stroke)
        }
        return true
    }

    /// Removes the last stroke from the drawing reference, the active item, or the draft. Taking
    /// back a drawing reference's only stroke removes the reference and puts the `@` back in place of
    /// its token.
    @discardableResult
    func undoStroke() -> Bool {
        if let drawing = drawingReference {
            let kept = Array(drawing.strokes.dropLast())
            annotations.redraw(drawing.number, strokes: kept)
            if !kept.isEmpty { return true }
            let token = drawing.token + " "
            if text.hasSuffix(token) {
                text = String(text.dropLast(token.count)) + "@"
                drawsReference = true
            }
            drawingNumber = nil
            return true
        }
        guard !strokes.isEmpty else { return false }
        if editing != nil {
            strokeRevision = Array(strokes.dropLast())
        } else {
            draftStrokes.removeLast()
            if draftStrokes.isEmpty && draft.isEmpty {
                annotations.releaseTrailingReservation()
            }
        }
        return true
    }

    private var strokesChanged: Bool {
        guard let editing else { return false }
        return strokes != editing.strokes
    }

    /// An item needs text or a drawing.
    var canSubmit: Bool {
        let text = trimmed(text)
        guard !text.isEmpty || !strokes.isEmpty else { return false }
        guard let editing else { return true }
        return text != editing.text || strokesChanged
    }

    /// Closing would lose a new item's text/strokes or unsaved changes to an existing one.
    var isTyping: Bool {
        !trimmed(draft).isEmpty || !draftStrokes.isEmpty || (editing != nil && canSubmit)
    }

    /// A tap inside an item's box selects that item, so its feedback comes back. Tapping the same
    /// spot again drills down to the most specific node; the chain still reaches every level.
    /// Screens and layers cover everything, so their feedback never captures a tap.
    /// In Draw mode (outside `@` referencing) and while drawing a reference, a tap does nothing.
    func pick(at point: CGPoint) {
        if isDrawingReference { return }
        let id = capture.hitTest(point)
        if isReferencing { return pickReference(id) }
        if mode == .draw { return }
        let flagged = Set(items.filter { $0.target > 0 }.map(\.target))
        let level = capture.path(from: id).firstIndex { flagged.contains($0.id) && $0.kind != .screen && $0.kind != .layer } ?? 0
        let drillsDown = id == picked && self.level == level
        retarget {
            picked = id
            self.level = drillsDown ? 0 : level
        }
    }

    func select(_ id: Node.ID) {
        retarget {
            picked = id
            level = 0
        }
    }

    /// Opens an existing item for editing by its id, including Screen-level drawings.
    func editItem(_ id: FeedbackItem.ID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let before = editingID
        picked = item.target
        level = 0
        editingID = item.id
        drawingNumber = nil
        if editingID != before {
            revision = nil
            strokeRevision = nil
        }
        if !isReferencing { referencePick = nil }
    }

    func step(to level: Int) {
        retarget { self.level = level }
    }

    /// Unsaved changes stay while the same item remains edited, such as a second tap on it.
    private func retarget(_ change: () -> Void) {
        let before = editingID
        drawingNumber = nil
        change()
        let targetID = target.id
        editingID = targetID > 0 ? items.first { $0.target == targetID }?.id : nil
        if editingID != before {
            revision = nil
            strokeRevision = nil
        }
        if !isReferencing { referencePick = nil }
    }

    func submit() {
        let text = trimmed(text)
        let currentStrokes = strokes
        guard !text.isEmpty || !currentStrokes.isEmpty else { return }
        if let editing {
            annotations.update(editing.id, text: text, strokes: currentStrokes)
            revision = nil
            strokeRevision = nil
        } else {
            draft = ""
            draftStrokes = []
            annotations.submit(text, on: target.id, strokes: currentStrokes)
        }
        select(0)
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The x in the field: removes the item being edited, or clears a new item's draft text and strokes.
    func discard() {
        if let editing {
            remove(editing.id)
        } else {
            draft = ""
            draftStrokes = []
            referencePick = nil
            drawsReference = false
            drawingNumber = nil
            annotations.releaseTrailingReservation()
        }
    }

    func remove(_ id: FeedbackItem.ID) {
        if editingID == id {
            editingID = nil
            revision = nil
            strokeRevision = nil
        }
        annotations.remove(id)
        if !isReferencing { referencePick = nil }
    }

    var json: String { Report.json(capture, annotations) }
    var compactJSON: String { Report.json(capture, annotations, pretty: false) }
}

/// Tapping a toast with a link opens it, such as the task a post created. One with a failure is red and stays
/// until it is tapped, which opens the failure in full.
struct Toast: Equatable {
    let text: String
    var link: URL?
    var failure: Failure?

    struct Failure: Equatable {
        let problem: Problem
    }
}
