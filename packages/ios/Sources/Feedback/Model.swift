import CoreGraphics
import Foundation

struct CodeLocation: Hashable, Sendable {
    let file: String
    let line: Int

    var description: String { "\(file):\(line)" }
}

struct Node: Identifiable, Hashable, Sendable {
    typealias ID = Int

    enum Kind: Hashable, Sendable {
        case screen
        case layer
        case component(CodeLocation)
        case element(role: String)
    }

    let id: ID
    let parent: ID?
    let layer: Int
    let kind: Kind
    let name: String
    /// Visible text of an element: its accessibility label and value.
    let label: String?
    let frame: CGRect
    let data: String?

    var source: CodeLocation? {
        if case .component(let source) = kind { source } else { nil }
    }

    var title: String {
        guard let label, !label.isEmpty else { return name }
        return "\(name) \"\(label)\""
    }
}

struct ContextEntry: Hashable, Sendable {
    let name: String
    let value: String
}

struct Capture: @unchecked Sendable {
    let date: Date
    /// Size of the whole capture. Taller than the device screen when a scroll view was captured
    /// at full length.
    let screen: CGSize
    /// The part of the capture that was on screen when it was taken.
    let visible: CGRect
    let scale: CGFloat
    let image: CGImage
    /// Indexed by `Node.ID`; node 0 is the whole screen.
    let nodes: [Node]
    let environment: [ContextEntry]
    let context: [ContextEntry]
    /// The topmost navigation title, or the selected tab's when no bar has one.
    var screenName: String? = nil

    var root: Node { nodes[0] }

    /// The node and its ancestors, from the node itself up to the screen.
    func path(from id: Node.ID) -> [Node] {
        var path: [Node] = []
        var current: Node.ID? = id
        while let id = current {
            path.append(nodes[id])
            current = nodes[id].parent
        }
        return path
    }

    /// Picks the most specific node under a point: only the topmost layer covering the point
    /// competes, so a sheet hides the screen it covers.
    func hitTest(_ point: CGPoint) -> Node.ID {
        let layers = nodes.filter { $0.kind == .layer && $0.frame.contains(point) }
        let layer = layers.map(\.layer).max() ?? 0
        let depth = depths
        let candidates = nodes.filter { $0.layer == layer && $0.frame.contains(point) && $0.kind != .screen }
        let best = candidates.min { a, b in
            let areaA = a.frame.width * a.frame.height, areaB = b.frame.width * b.frame.height
            return areaA != areaB ? areaA < areaB : depth[a.id] > depth[b.id]
        }
        return best?.id ?? 0
    }

    /// Nodes that play the same part as `id` in sibling components: the same button in every
    /// row of a list. Siblings are components with the same tag as a component on the node's path
    /// and the same enclosing component, so rows wrapped one by one in a `NavigationLink` still
    /// match. Inside each, the node is found by walking down the same kinds at the same positions.
    /// The nearest component with siblings wins, so a tagged view inside a repeated row matches
    /// its copies in the other rows.
    func similar(to id: Node.ID) -> [Node.ID] {
        let path = path(from: id)
        let children = children
        for anchor in path.indices where path[anchor].source != nil {
            let component = path[anchor]
            let context = enclosing(component.id)
            let steps = path[..<anchor].map { node in
                (kind: node.kind, index: children[node.parent!].filter { nodes[$0].kind == node.kind }.firstIndex(of: node.id)!)
            }
            let matches = nodes.filter { $0.id != component.id && $0.kind == component.kind && enclosing($0.id) == context }.compactMap { sibling in
                steps.reversed().reduce(Optional(sibling.id)) { current, step in
                    guard let current else { return nil }
                    let matching = children[current].filter { nodes[$0].kind == step.kind }
                    return step.index < matching.count ? matching[step.index] : nil
                }
            }
            if !matches.isEmpty { return matches }
        }
        return []
    }

    /// The nearest component, layer, or screen above a node.
    private func enclosing(_ id: Node.ID) -> Node.ID? {
        path(from: id).dropFirst().first { $0.source != nil || $0.kind == .layer || $0.kind == .screen }?.id
    }

    func nearestComponent(from id: Node.ID) -> Node? {
        path(from: id).first { $0.source != nil }
    }

    var children: [[Node.ID]] {
        var children = Array(repeating: [Node.ID](), count: nodes.count)
        for node in nodes { if let parent = node.parent { children[parent].append(node.id) } }
        return children
    }

    var depths: [Int] {
        var depths = Array(repeating: 0, count: nodes.count)
        for node in nodes { if let parent = node.parent { depths[node.id] = depths[parent] + 1 } }
        return depths
    }
}

struct FeedbackItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let number: Int
    let target: Node.ID
    var text: String
    var strokes: [Stroke]

    init(id: UUID = UUID(), number: Int, target: Node.ID, text: String, strokes: [Stroke] = []) {
        self.id = id
        self.number = number
        self.target = target
        self.text = text
        self.strokes = strokes
    }
}

/// What feedback text points at with a token such as `@1_Dialog`: a node, or a freehand drawing
/// such as `@2_Drawing`, which sits on node 0 and carries its strokes.
struct Reference: Hashable, Sendable {
    let number: Int
    let target: Node.ID
    let token: String
    var strokes: [Stroke] = []

    var tag: String { "@\(number)" }
}

/// Everything a share exports besides the capture. Items and references share one count: a node
/// takes the next number and color the first time it is flagged or referenced, and keeps them for
/// the capture, so no two boxes show the same number. Each Screen-level item (including pure
/// drawings) takes its own slot so multiple drawings can coexist on the same screen. A new item
/// that references other nodes or has draft strokes holds its number before theirs. Removing an
/// item leaves its number unused, since tokens in other texts may still name it.
struct Annotations: Sendable {
    private enum Slot: Equatable, Sendable {
        case node(Node.ID)
        case item(FeedbackItem.ID)
        case drawing(UUID)
        case reserved
    }

    private(set) var items: [FeedbackItem] = []
    private(set) var references: [Reference] = []
    /// Occupied number slots in order.
    private var marked: [Slot] = []

    func colorIndex(of node: Node.ID) -> Int { marked.firstIndex(of: .node(node)) ?? marked.count }

    /// The color index a new draft on `target` would take, honoring any reserved slot.
    func draftColorIndex(for target: Node.ID) -> Int {
        if target > 0, let existing = marked.firstIndex(of: .node(target)) { return existing }
        return marked.firstIndex(of: .reserved) ?? marked.count
    }

    /// The color index the next new slot takes, after the reservation a new item makes first when
    /// `reserving`.
    func nextColorIndex(reserving: Bool) -> Int {
        marked.count + (reserving && !marked.contains(.reserved) ? 1 : 0)
    }

    /// The node's number, or the one it would take next.
    func number(of node: Node.ID) -> Int { colorIndex(of: node) + 1 }

    /// Updates the target's item (for non-Screen nodes), or adds a new one.
    @discardableResult
    mutating func submit(_ text: String, on target: Node.ID, strokes: [Stroke] = []) -> FeedbackItem {
        if target > 0 {
            if let index = items.firstIndex(where: { $0.target == target }) {
                items[index].text = text
                items[index].strokes = strokes
                return items[index]
            }
            let slot: Int
            if let existing = marked.firstIndex(of: .node(target)) {
                releaseTrailingReservation()
                slot = existing
            } else if let held = marked.firstIndex(of: .reserved) {
                marked[held] = .node(target)
                slot = held
            } else {
                slot = marked.count
                marked.append(.node(target))
            }
            let item = FeedbackItem(number: slot + 1, target: target, text: text, strokes: strokes)
            items.append(item)
            return item
        }
        let id = UUID()
        let slot: Int
        if let held = marked.firstIndex(of: .reserved) {
            marked[held] = .item(id)
            slot = held
        } else {
            slot = marked.count
            marked.append(.item(id))
        }
        let item = FeedbackItem(id: id, number: slot + 1, target: 0, text: text, strokes: strokes)
        items.append(item)
        return item
    }

    /// Updates an existing item in place by id, preserving its number and target.
    mutating func update(_ id: FeedbackItem.ID, text: String, strokes: [Stroke]) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].text = text
        items[index].strokes = strokes
    }

    /// Holds the next number for the new item being written, so the nodes it references number
    /// after it.
    mutating func reserve() {
        if !marked.contains(.reserved) { marked.append(.reserved) }
    }

    /// Drops an unused reservation at the end of the sequence so abandoning a fresh draft leaves no gap.
    mutating func releaseTrailingReservation() {
        while marked.last == .reserved { marked.removeLast() }
    }

    mutating func remove(_ id: FeedbackItem.ID) {
        items.removeAll { $0.id == id }
    }

    /// The node's reference. A node referenced again gets the same one.
    mutating func reference(_ node: Node) -> Reference {
        if let reference = references.first(where: { $0.target == node.id && $0.strokes.isEmpty }) { return reference }
        let words = node.name.split { !($0.isLetter || $0.isNumber) }.joined(separator: "_")
        mark(node.id)
        let number = number(of: node.id)
        let reference = Reference(number: number, target: node.id, token: "@\(number)_\(words.isEmpty ? "Node" : words)")
        references.append(reference)
        return reference
    }

    /// A new drawing reference on node 0, with the next number. Every drawing is its own reference.
    mutating func drawing(_ stroke: Stroke) -> Reference {
        marked.append(.drawing(UUID()))
        let number = marked.count
        let reference = Reference(number: number, target: 0, token: "@\(number)_Drawing", strokes: [stroke])
        references.append(reference)
        return reference
    }

    /// Replaces a drawing reference's strokes. Without strokes it is gone, and its number is free
    /// again when it was the last.
    mutating func redraw(_ number: Int, strokes: [Stroke]) {
        guard let index = references.firstIndex(where: { $0.number == number }), !references[index].strokes.isEmpty else { return }
        if !strokes.isEmpty {
            references[index].strokes = strokes
            return
        }
        references.remove(at: index)
        if marked.count == number { marked.removeLast() }
    }

    private mutating func mark(_ node: Node.ID) {
        if !marked.contains(.node(node)) { marked.append(.node(node)) }
    }

    /// The references some item's text names, by number.
    var used: [Reference] { references(in: items.map(\.text)) }

    func references(in texts: [String]) -> [Reference] {
        let tokens = Set(texts.flatMap { segments($0).compactMap(\.reference?.token) })
        return references.filter { tokens.contains($0.token) }.sorted { $0.number < $1.number }
    }

    /// The text split into plain runs and reference tokens. A token followed by more letters is
    /// plain text, since it names nothing.
    func segments(_ text: String) -> [(text: String, reference: Reference?)] {
        var segments: [(text: String, reference: Reference?)] = []
        func plain(_ text: Substring) {
            guard !text.isEmpty else { return }
            if let last = segments.last, last.reference == nil {
                segments[segments.count - 1].text += text
            } else {
                segments.append((String(text), nil))
            }
        }
        var rest = text[...]
        while let match = rest.firstMatch(of: /@\d+_\w+/) {
            if let reference = references.first(where: { $0.token == match.output }) {
                plain(rest[..<match.range.lowerBound])
                segments.append((reference.token, reference))
            } else {
                plain(rest[..<match.range.upperBound])
            }
            rest = rest[match.range.upperBound...]
        }
        plain(rest)
        return segments
    }
}
