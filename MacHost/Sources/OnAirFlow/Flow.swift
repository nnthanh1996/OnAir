import Foundation

/// A rule flow: nodes joined by edges. Pure data; the registry says what each node may do.
public struct Flow: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case draft, enabled }
    /// What the flow reacts to. A flow only ever sees events of its own scope.
    public enum Scope: String, Codable, Sendable { case feed, approval }

    public var id: UUID
    public var name: String
    public var status: Status
    public var scope: Scope
    /// Lower runs first.
    public var priority: Int
    public var nodes: [Node]
    public var edges: [Edge]

    public init(id: UUID = UUID(), name: String, status: Status = .draft, scope: Scope, priority: Int = 0,
                nodes: [Node] = [], edges: [Edge] = []) {
        self.id = id; self.name = name; self.status = status; self.scope = scope
        self.priority = priority; self.nodes = nodes; self.edges = edges
    }

    public func node(_ id: UUID) -> Node? { nodes.first { $0.id == id } }

    /// The edge leaving `node` through `port`. A port has at most one edge (the validator checks).
    public func edge(from node: UUID, port: String) -> Edge? {
        edges.first { $0.from == node && $0.port == port }
    }
}

public struct Node: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Registry key, e.g. `cond.risk`.
    public var kind: String
    public var params: [String: Param]
    /// Canvas position. The engine ignores it.
    public var x: Double
    public var y: Double

    public init(id: UUID = UUID(), kind: String, params: [String: Param] = [:], x: Double = 0, y: Double = 0) {
        self.id = id; self.kind = kind; self.params = params; self.x = x; self.y = y
    }
}

public struct Edge: Codable, Equatable, Sendable {
    public var from: UUID
    /// Output port of `from`, e.g. `yes`, `no`, `next`, `timeout`.
    public var port: String
    public var to: UUID

    public init(from: UUID, port: String = "next", to: UUID) {
        self.from = from; self.port = port; self.to = to
    }
}

extension Node {
    public func string(_ name: String) -> String? { if case .string(let v)? = params[name] { v } else { nil } }
    public func int(_ name: String) -> Int? { if case .int(let v)? = params[name] { v } else { nil } }
    public func choice(_ name: String) -> String? { if case .choice(let v)? = params[name] { v } else { nil } }
    public func list(_ name: String) -> [String]? { if case .list(let v)? = params[name] { v } else { nil } }
    public func duration(_ name: String) -> Double? { if case .duration(let v)? = params[name] { v } else { nil } }
}
