import CoreGraphics
import Foundation

/// The JSON export: everything the capture knows except the image.
enum Report {
    static func format(_ value: CGFloat) -> String {
        guard value.isFinite else { return "\(value)" }
        return value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(format: "%.1f", Double(value))
    }
}

extension Report {
    /// The `device` part of a saved webhook's post: the environment as one object, with sorted keys
    /// as on the web.
    static func deviceJSON(_ environment: [ContextEntry]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let object = Dictionary(environment.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
        return String(decoding: (try? encoder.encode(object)) ?? Data("{}".utf8), as: UTF8.self)
    }

    static func json(_ capture: Capture, _ annotations: Annotations, pretty: Bool = true) -> String {
        let document = JSONDocument(
            app: capture.environment.first { $0.name == "App" }?.value ?? "App",
            captured: capture.date,
            size: .init(width: rounded(capture.screen.width), height: rounded(capture.screen.height)),
            visible: .init(capture.visible),
            environment: capture.environment.map { .init(name: $0.name, value: $0.value) },
            items: annotations.items.map { item in
                .init(
                    number: item.number, text: item.text, target: item.target, title: capture.nodes[item.target].title,
                    path: capture.path(from: item.target).reversed().map(\.id),
                    code: capture.nearestComponent(from: item.target)?.source?.description,
                    strokes: item.strokes.isEmpty ? nil : item.strokes.map(Strokes.format)
                )
            },
            references: annotations.used.map { reference in
                .init(
                    number: reference.number, token: reference.token, target: reference.target, title: capture.nodes[reference.target].title,
                    path: capture.path(from: reference.target).reversed().map(\.id),
                    code: capture.nearestComponent(from: reference.target)?.source?.description,
                    strokes: reference.strokes.isEmpty ? nil : reference.strokes.map(Strokes.format)
                )
            },
            context: capture.context.map { .init(name: $0.name, value: $0.value) },
            nodes: capture.nodes.map(JSONDocument.TreeNode.init)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        // Plain structs of strings and numbers, with non-finite numbers handled above, cannot fail to encode.
        return String(decoding: try! encoder.encode(document), as: UTF8.self)
    }

    fileprivate static func rounded(_ value: CGFloat) -> Double { (Double(value) * 10).rounded() / 10 }
}

private struct JSONDocument: Encodable {
    struct Entry: Encodable {
        let name: String
        let value: String
    }

    struct Size: Encodable {
        let width: Double
        let height: Double
    }

    struct Rect: Encodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        init(_ rect: CGRect) {
            x = Report.rounded(rect.minX)
            y = Report.rounded(rect.minY)
            width = Report.rounded(rect.width)
            height = Report.rounded(rect.height)
        }
    }

    struct Item: Encodable {
        let number: Int
        let text: String
        let target: Int
        let title: String
        /// Node ids from the screen down to the target.
        let path: [Int]
        let code: String?
        let strokes: [String]?
    }

    struct Reference: Encodable {
        let number: Int
        let token: String
        let target: Int
        let title: String
        let path: [Int]
        let code: String?
        let strokes: [String]?
    }

    struct TreeNode: Encodable {
        let id: Int
        let parent: Int?
        let layer: Int
        let kind: String
        let name: String
        let label: String?
        let frame: Rect
        let source: String?
        let data: String?

        init(_ node: Node) {
            id = node.id
            parent = node.parent
            layer = node.layer
            kind = switch node.kind {
            case .screen: "screen"
            case .layer: "layer"
            case .component: "component"
            case .element: "element"
            }
            name = node.name
            label = node.label
            frame = Rect(node.frame)
            source = node.source?.description
            data = node.data
        }
    }

    let app: String
    let captured: Date
    let size: Size
    let visible: Rect
    let environment: [Entry]
    let items: [Item]
    let references: [Reference]
    let context: [Entry]
    let nodes: [TreeNode]
}
