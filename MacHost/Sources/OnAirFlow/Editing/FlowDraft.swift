import Foundation

/// A flow being edited. Every operation keeps the flow structurally sound (no dangling edges, no
/// repeated edge, exactly one trigger), so the validator only has to report what the
/// user still has to fill in. Pure value type: the editor model owns the undo-free state.
public struct FlowDraft: Equatable, Sendable {
    public internal(set) var flow: Flow
    public let catalog: Catalog

    public init(flow: Flow, catalog: Catalog = .v1) {
        self.flow = flow
        self.catalog = catalog
    }

    /// Two drafts are equal when their flows are; the catalog is configuration, not content.
    public static func == (a: FlowDraft, b: FlowDraft) -> Bool { a.flow == b.flow }

    /// A new draft holding only the starting block for `scope`.
    public static func blank(scope: Flow.Scope, name: String, catalog: Catalog = .v1) -> FlowDraft {
        var draft = FlowDraft(flow: Flow(name: name, scope: scope), catalog: catalog)
        let trigger = scope == .feed ? "trigger.notification" : "trigger.approval"
        draft.addNode(trigger, at: CanvasPoint(x: 40, y: 40))
        return draft
    }

    // MARK: blocks

    /// Adds a block of `kindID` with required settings pre-filled where a sensible value exists.
    /// Nil for an unknown kind, a kind not allowed in this scope, or a second trigger.
    @discardableResult
    public mutating func addNode(_ kindID: String, at point: CanvasPoint) -> UUID? {
        guard let kind = catalog[kindID], kind.scopes.contains(flow.scope) else { return nil }
        if kind.category == .trigger, flow.nodes.contains(where: { catalog[$0.kind]?.category == .trigger }) {
            return nil
        }
        let params = Self.defaultParams(for: kind)
        let at = CanvasGeometry.snapped(point)
        let node = Node(kind: kindID, params: params, x: at.x, y: at.y)
        flow.nodes.append(node)
        return node.id
    }

    /// The required settings that have a sensible starting value.
    static func defaultParams(for kind: NodeKind) -> [String: Param] {
        var params: [String: Param] = [:]
        for spec in kind.params where spec.required {
            if let value = Inspector.defaultValue(for: spec) { params[spec.name] = value }
        }
        return params
    }

    public mutating func moveNode(_ id: UUID, to point: CanvasPoint) {
        guard let i = flow.nodes.firstIndex(where: { $0.id == id }) else { return }
        // Never left or above the canvas origin, where a block could not be reached again.
        let at = CanvasGeometry.snapped(CanvasPoint(x: max(0, point.x), y: max(0, point.y)))
        flow.nodes[i].x = at.x
        flow.nodes[i].y = at.y
    }

    /// Removes a block and every wire to or from it. The trigger stays: without it the flow could
    /// never run, and the palette has no way to add one back.
    @discardableResult
    public mutating func removeNode(_ id: UUID) -> Bool {
        guard let node = flow.node(id), catalog[node.kind]?.category != .trigger else { return false }
        dropLinks(touching: id)
        flow.nodes.removeAll { $0.id == id }
        flow.edges.removeAll { $0.from == id || $0.to == id }
        return true
    }

    public mutating func setParam(_ node: UUID, _ name: String, _ value: Param?) {
        guard let i = flow.nodes.firstIndex(where: { $0.id == node }) else { return }
        flow.nodes[i].params[name] = value
    }

    public mutating func rename(_ name: String) { flow.name = name }

    // MARK: wires

    /// Wires `port` of `from` to `to`, replacing any wire already on that port. Returns false, and
    /// changes nothing, for a block to itself, a port the block does not have, or a target that
    /// takes no input (a trigger, "any state").
    @discardableResult
    public mutating func connect(from: UUID, port: String, to: UUID) -> Bool {
        guard from != to,
              let source = flow.node(from), let sourceKind = catalog[source.kind], sourceKind.ports.contains(port),
              let target = flow.node(to), let targetKind = catalog[target.kind], CanvasGeometry.acceptsInput(targetKind)
        else { return false }
        flow.edges.removeAll { $0.from == from && $0.port == port }
        flow.edges.append(Edge(from: from, port: port, to: to))
        return true
    }

    /// Removes the edge to `to`, or every edge on the port when `to` is nil.
    public mutating func disconnect(from: UUID, port: String, to: UUID? = nil) {
        flow.edges.removeAll { $0.from == from && $0.port == port && (to == nil || $0.to == to) }
    }

    // MARK: checking

    public var report: ValidationReport { FlowValidator.validate(flow, catalog: catalog) }

    public func issues(for node: UUID) -> [FlowIssue] {
        report.issues.filter { $0.node == node }
    }
}
