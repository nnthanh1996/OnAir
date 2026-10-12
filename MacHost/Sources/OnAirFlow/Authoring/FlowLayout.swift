import Foundation

/// Places the blocks of a flow that has no positions yet (one a model wrote): a column per step
/// from the trigger, siblings stacked in rows. Positions sit on the canvas grid.
public enum FlowLayout {
    static let margin = 40.0
    /// Block width plus a gap, kept a multiple of the grid.
    static let columnPitch = 240.0
    /// Block height plus a gap, kept a multiple of the grid.
    static let rowPitch = 100.0

    public static func arrange(_ flow: Flow, catalog: Catalog = .v1) -> Flow {
        var depth: [UUID: Int] = [:]
        var queue = flow.nodes
            .filter { catalog[$0.kind]?.category == .trigger || $0.kind == KindID.any }
            .map(\.id)
        for id in queue { depth[id] = 0 }
        var head = 0
        while head < queue.count {
            let id = queue[head]
            head += 1
            for edge in flow.edges where edge.from == id && depth[edge.to] == nil {
                depth[edge.to] = (depth[id] ?? 0) + 1
                queue.append(edge.to)
            }
        }
        var nextRow: [Int: Int] = [:]
        var result = flow
        for i in result.nodes.indices {
            let column = depth[result.nodes[i].id] ?? 0
            let row = nextRow[column, default: 0]
            nextRow[column] = row + 1
            result.nodes[i].x = margin + columnPitch * Double(column)
            result.nodes[i].y = margin + rowPitch * Double(row)
        }
        return result
    }
}
