import Foundation

public struct CanvasPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// A cubic Bézier between two ports.
public struct CanvasCurve: Equatable, Sendable {
    public var start: CanvasPoint
    public var control1: CanvasPoint
    public var control2: CanvasPoint
    public var end: CanvasPoint
}

/// The canvas's pure math. Blocks are `nodeWidth` × `nodeHeight` rectangles whose top-left corner
/// is the node's `x`/`y`. Input is on the left edge, outputs are spread down the right edge.
public enum CanvasGeometry {
    public static let nodeWidth = 176.0
    public static let nodeHeight = 60.0
    public static let grid = 20.0

    public static func snapped(_ value: Double) -> Double {
        let result = (value / grid).rounded() * grid
        return result == 0 ? 0 : result // no negative zero
    }

    public static func snapped(_ p: CanvasPoint) -> CanvasPoint {
        CanvasPoint(x: snapped(p.x), y: snapped(p.y))
    }

    public static func inputAnchor(of node: Node) -> CanvasPoint {
        CanvasPoint(x: node.x, y: node.y + nodeHeight / 2)
    }

    /// Nil when `kind` has no such port.
    public static func outputAnchor(of node: Node, port: String, kind: NodeKind) -> CanvasPoint? {
        guard let index = kind.ports.firstIndex(of: port) else { return nil }
        let y = node.y + nodeHeight * Double(index + 1) / Double(kind.ports.count + 1)
        return CanvasPoint(x: node.x + nodeWidth, y: y)
    }

    /// Triggers start a flow and "any state" is a source only, so nothing may lead into them.
    public static func acceptsInput(_ kind: NodeKind) -> Bool {
        kind.category != .trigger && kind.id != KindID.any
    }

    /// The block under `p` that a wire may end on. Later nodes draw on top, so they win.
    public static func inputNode(at p: CanvasPoint, in flow: Flow, catalog: Catalog, excluding: UUID?) -> UUID? {
        flow.nodes.last { node in
            guard node.id != excluding, let kind = catalog[node.kind], acceptsInput(kind) else { return false }
            return p.x >= node.x && p.x <= node.x + nodeWidth && p.y >= node.y && p.y <= node.y + nodeHeight
        }?.id
    }

    public static func curve(from a: CanvasPoint, to b: CanvasPoint) -> CanvasCurve {
        let offset = max(40, abs(b.x - a.x) / 2)
        return CanvasCurve(start: a, control1: CanvasPoint(x: a.x + offset, y: a.y),
                           control2: CanvasPoint(x: b.x - offset, y: b.y), end: b)
    }

    /// Where a new block goes: the corner for the first one, otherwise right of the rightmost block.
    public static func freeSpot(in flow: Flow) -> CanvasPoint {
        guard let rightmost = flow.nodes.max(by: { $0.x < $1.x }) else { return CanvasPoint(x: 40, y: 40) }
        return CanvasPoint(x: rightmost.x + nodeWidth + 60, y: rightmost.y)
    }
}
