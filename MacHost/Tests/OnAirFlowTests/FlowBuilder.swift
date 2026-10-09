import Foundation
@testable import OnAirFlow

/// Builds small flows for tests.
struct FlowBuilder {
    var nodes: [Node] = []
    var edges: [Edge] = []

    @discardableResult
    mutating func add(_ kind: String, _ params: [String: Param] = [:]) -> UUID {
        let node = Node(id: UUID(), kind: kind, params: params, x: 0, y: 0)
        nodes.append(node)
        return node.id
    }

    mutating func link(_ from: UUID, _ port: String = "next", to: UUID) {
        edges.append(Edge(from: from, port: port, to: to))
    }

    func flow(scope: Flow.Scope, name: String = "Test", status: Flow.Status = .draft, priority: Int = 0) -> Flow {
        Flow(id: UUID(), name: name, status: status, scope: scope, priority: priority, nodes: nodes, edges: edges)
    }
}
