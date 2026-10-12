import Foundation

/// A path from one place (the trigger or a state) to another, with at most one rule on it.
/// Stored as ordinary nodes and edges: `from → rule → to`, or a single edge when there is no rule.
public struct Link: Equatable, Identifiable, Sendable {
    public var from: UUID
    /// The port the link leaves `from` by: `next`, or `timeout` for a timed transition.
    public var port: String
    public var to: UUID
    public var rule: Node?

    public init(from: UUID, port: String, to: UUID, rule: Node?) {
        self.from = from; self.port = port; self.to = to; self.rule = rule
    }

    /// Identifies the pair, not the port or the rule, so it survives a rule change.
    public var id: String { "\(from.uuidString)>\(to.uuidString)" }
}

/// How the editor sees a flow: places joined by links, plus whatever cannot be shown as a link.
public struct FlowLinks: Equatable, Sendable {
    public var links: [Link]
    /// Blocks to draw: places, and rule nodes that do not collapse into a link.
    public var cards: [Node]
    /// Edges that touch a card rule node, drawn as wires between ports.
    public var wires: [Edge]

    /// A rule node collapses into a link when exactly one place leads into it and it leads on to
    /// exactly one other place by its `yes` (condition) or `next` (action) port. Anything else — a
    /// `no` branch, a chain, a fan-in, an action that ends the flow — stays a card, so flows made
    /// before links existed, and the AI's, open unchanged.
    public static func project(_ flow: Flow, catalog: Catalog = .v1) -> FlowLinks {
        func category(_ id: UUID) -> Category? { flow.node(id).flatMap { catalog[$0.kind] }?.category }
        func isPlace(_ id: UUID) -> Bool { category(id) == .trigger || category(id) == .state }
        func acceptsInput(_ id: UUID) -> Bool { flow.node(id).flatMap { catalog[$0.kind] }.map(CanvasGeometry.acceptsInput) ?? false }

        var collapsed: [UUID: UUID] = [:] // rule node → the place its link ends at
        for node in flow.nodes {
            guard let cat = category(node.id), cat == .condition || cat == .action else { continue }
            let inbound = flow.edges.filter { $0.to == node.id }
            let outbound = flow.edges.filter { $0.from == node.id }
            guard inbound.count == 1, outbound.count == 1, isPlace(inbound[0].from),
                  outbound[0].port == (cat == .condition ? "yes" : "next"),
                  isPlace(outbound[0].to), acceptsInput(outbound[0].to), outbound[0].to != inbound[0].from
            else { continue }
            collapsed[node.id] = outbound[0].to
        }

        // At most one link per (from, to) pair, so link ids are unique. The first edge wins; a later
        // one for the same pair stays a card (rule) or a wire (plain edge).
        var links: [Link] = []
        var seen = Set<String>()
        var plainLinkEdges = Set<Int>()
        for (i, edge) in flow.edges.enumerated() where isPlace(edge.from) {
            if let rule = flow.node(edge.to), let end = collapsed[rule.id] {
                if seen.insert("\(edge.from)>\(end)").inserted {
                    links.append(Link(from: edge.from, port: edge.port, to: end, rule: rule))
                } else {
                    collapsed[rule.id] = nil
                }
            } else if isPlace(edge.to), seen.insert("\(edge.from)>\(edge.to)").inserted {
                links.append(Link(from: edge.from, port: edge.port, to: edge.to, rule: nil))
                plainLinkEdges.insert(i)
            }
        }
        let cards = flow.nodes.filter { collapsed[$0.id] == nil }
        let wires = flow.edges.enumerated().filter { i, e in
            collapsed[e.from] == nil && collapsed[e.to] == nil && !plainLinkEdges.contains(i)
        }.map(\.element)
        return FlowLinks(links: links, cards: cards, wires: wires)
    }
}
