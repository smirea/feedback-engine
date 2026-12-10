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
            if !isReferencing { referencePick = nil }
        }
    }

    var strokes: [Stroke] {
        editing.map { strokeRevision ?? $0.strokes } ?? draftStrokes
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
        referencePick = node
        referenceLevel = 0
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

    /// Simplifies and appends a freehand stroke to the active item or draft. Returns false when dropped as too short.
    @discardableResult
    func addStroke(_ rawPoints: [CGPoint]) -> Bool {
        let stroke = Strokes.simplify(rawPoints)
        guard stroke.count >= 2 else { return false }
        if editing != nil {
            strokeRevision = strokes + [stroke]
        } else {
            annotations.reserve()
            draftStrokes.append(stroke)
        }
        return true
    }

    /// Removes the last stroke from the active item or draft.
    @discardableResult
    func undoStroke() -> Bool {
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

    var canSubmit: Bool {
        let text = trimmed(text)
        guard !text.isEmpty else { return false }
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
    /// In Draw mode (outside `@` referencing), a tap does nothing.
    func pick(at point: CGPoint) {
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
        guard !text.isEmpty else { return }
        let currentStrokes = strokes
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
