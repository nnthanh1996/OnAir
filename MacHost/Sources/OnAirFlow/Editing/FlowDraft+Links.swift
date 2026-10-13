import Foundation

/// Link operations. A link is `from → rule → to` stored as plain nodes and edges, so every
/// operation here edits ordinary flow data and leaves the flow sound.
extension FlowDraft {
    public var links: FlowLinks { FlowLinks.project(flow, catalog: catalog) }

    /// The trigger and the states: the blocks links join.
    public func isPlace(_ id: UUID) -> Bool {
        guard let kind = flow.node(id).flatMap({ catalog[$0.kind] }) else { return false }
        return kind.category == .trigger || kind.category == .state
    }

    /// Draws a plain link. False, changing nothing, for a link to itself, from a block that is not a
    /// place, to anything but a state, or between a pair that is already linked.
    @discardableResult
    public mutating func addLink(from: UUID, to: UUID) -> Bool {
        guard from != to, isPlace(from), let target = flow.node(to), let kind = catalog[target.kind],
              kind.category == .state, CanvasGeometry.acceptsInput(kind),
              !links.links.contains(where: { $0.from == from && $0.to == to })
        else { return false }
        flow.edges.append(Edge(from: from, port: "next", to: to))
        return true
    }

    /// Puts a condition or action on the link, replacing its rule or timer. Returns the rule's node
    /// id so the caller can show its settings; nil, changing nothing, for an unknown link or a
    /// kind that is not a condition or action allowed in this flow.
    @discardableResult
    public mutating func setRule(_ linkID: String, kind kindID: String) -> UUID? {
        guard let link = links.links.first(where: { $0.id == linkID }), let kind = catalog[kindID],
              kind.category == .condition || kind.category == .action, kind.scopes.contains(flow.scope),
              let from = flow.node(link.from), let to = flow.node(link.to)
        else { return nil }
        let at = CanvasGeometry.snapped(CanvasPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        let rule = Node(kind: kindID, params: Self.defaultParams(for: kind), x: at.x, y: at.y)
        let index = detach(link)
        flow.nodes.append(rule)
        flow.edges.insert(Edge(from: link.from, port: "next", to: rule.id), at: index)
        flow.edges.append(Edge(from: rule.id, port: kind.category == .condition ? "yes" : "next", to: link.to))
        return rule.id
    }

    /// Makes the link a timed transition: it leaves its state by `timeout` once `seconds` have
    /// passed. A state has one timer, and only a named state can have one.
    @discardableResult
    public mutating func setTimer(_ linkID: String, seconds: Double) -> Bool {
        guard seconds > 0, let link = links.links.first(where: { $0.id == linkID }),
              flow.node(link.from)?.kind == KindID.state,
              !flow.edges.contains(where: { $0.from == link.from && $0.port == "timeout" && !(link.port == "timeout" && $0.to == link.to) })
        else { return false }
        let index = detach(link)
        flow.edges.insert(Edge(from: link.from, port: "timeout", to: link.to), at: index)
        setParam(link.from, "after", .duration(seconds))
        return true
    }

    /// Back to a plain link that always passes.
    @discardableResult
    public mutating func clearRule(_ linkID: String) -> Bool {
        guard let link = links.links.first(where: { $0.id == linkID }) else { return false }
        let index = detach(link)
        flow.edges.insert(Edge(from: link.from, port: "next", to: link.to), at: index)
        return true
    }

    @discardableResult
    public mutating func removeLink(_ linkID: String) -> Bool {
        guard let link = links.links.first(where: { $0.id == linkID }) else { return false }
        detach(link)
        return true
    }

    mutating func dropLinks(touching id: UUID) {
        for link in links.links where link.from == id || link.to == id { removeLink(link.id) }
    }

    /// Removes the link's edges, its rule node and any timer, and returns where in `flow.edges` its
    /// first edge was, so a replacement keeps the link's place in the fan-out order.
    @discardableResult
    private mutating func detach(_ link: Link) -> Int {
        let entry = link.rule?.id ?? link.to
        var kept: [Edge] = []
        var index = flow.edges.count
        for edge in flow.edges {
            let isEntry = edge.from == link.from && edge.port == link.port && edge.to == entry
            let isExit = link.rule.map { edge.from == $0.id } ?? false
            if isEntry { index = kept.count }
            if !isEntry && !isExit { kept.append(edge) }
        }
        flow.edges = kept
        if let rule = link.rule { flow.nodes.removeAll { $0.id == rule.id } }
        if link.port == "timeout", !flow.edges.contains(where: { $0.from == link.from && $0.port == "timeout" }) { setParam(link.from, "after", nil) }
        return min(index, kept.count)
    }
}
