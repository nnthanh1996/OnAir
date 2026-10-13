import Foundation

public enum FlowIssue: Equatable, Sendable {
    case unknownKind(node: UUID, kind: String)
    case wrongScope(node: UUID)
    case unknownParam(node: UUID, name: String)
    case badParam(node: UUID, name: String)
    case missingParam(node: UUID, name: String)
    case noTrigger
    case multipleTriggers
    case danglingEdge(from: UUID, to: UUID)
    case unknownPort(node: UUID, port: String)
    case duplicatePort(node: UUID, port: String)
    case edgeIntoAny(node: UUID)
    case unreachable(node: UUID)
    case cycle
}

public struct ValidationReport: Equatable, Sendable {
    public var issues: [FlowIssue]
    /// Nodes whose kind can act without asking (auto-allow, auto-deny).
    public var riskyNodes: [UUID]
    public var isValid: Bool { issues.isEmpty }
}

public enum FlowValidator {
    public static func validate(_ flow: Flow, catalog: Catalog = .v1) -> ValidationReport {
        var issues: [FlowIssue] = []
        var risky: [UUID] = []

        for node in flow.nodes {
            guard let kind = catalog[node.kind] else {
                issues.append(.unknownKind(node: node.id, kind: node.kind))
                continue
            }
            if !kind.scopes.contains(flow.scope) { issues.append(.wrongScope(node: node.id)) }
            if kind.risk == .risky { risky.append(node.id) }
            for name in node.params.keys.sorted() {
                guard let spec = kind.params.first(where: { $0.name == name }) else {
                    issues.append(.unknownParam(node: node.id, name: name))
                    continue
                }
                // A legacy timer (`after`) keeps validating whatever its length; only a hold needs 1 min…24 h.
                var checked = spec
                if node.kind == KindID.state, name == "after", StateBehavior.of(node) != .hold { checked.durationRange = nil }
                if !checked.accepts(node.params[name]!) { issues.append(.badParam(node: node.id, name: name)) }
            }
            for spec in kind.params where spec.required && node.params[spec.name] == nil {
                issues.append(.missingParam(node: node.id, name: spec.name))
            }
            if node.kind == KindID.state { issues += behaviorIssues(node, scope: flow.scope) }
            if node.kind == KindID.time { issues += timeIssues(node) }
        }

        let triggers = flow.nodes.filter { catalog[$0.kind]?.category == .trigger }
        if triggers.isEmpty { issues.append(.noTrigger) }
        if triggers.count > 1 { issues.append(.multipleTriggers) }

        var used = Set<String>()
        for edge in flow.edges {
            guard let from = flow.node(edge.from), flow.node(edge.to) != nil else {
                issues.append(.danglingEdge(from: edge.from, to: edge.to))
                continue
            }
            if let kind = catalog[from.kind], !kind.ports.contains(edge.port) {
                issues.append(.unknownPort(node: from.id, port: edge.port))
            }
            if !used.insert("\(edge.from)|\(edge.port)|\(edge.to)").inserted {
                issues.append(.duplicatePort(node: from.id, port: edge.port))
            }
            if flow.node(edge.to)?.kind == KindID.any { issues.append(.edgeIntoAny(node: edge.to)) }
        }

        // Roots: the trigger, and every "any" node (it starts a transition from whatever state).
        var queue = flow.nodes.filter { catalog[$0.kind]?.category == .trigger || $0.kind == KindID.any }.map(\.id)
        var seen = Set<UUID>()
        while let id = queue.popLast() {
            guard seen.insert(id).inserted else { continue }
            queue.append(contentsOf: flow.edges.filter { $0.from == id }.map(\.to))
        }
        for node in flow.nodes where !seen.contains(node.id) { issues.append(.unreachable(node: node.id)) }

        if hasCycle(flow, catalog: catalog) { issues.append(.cycle) }
        return ValidationReport(issues: issues, riskyNodes: risky)
    }

    /// The Time window rules `ParamSpec` cannot express: hours come as a pair and differ.
    private static func timeIssues(_ node: Node) -> [FlowIssue] {
        let hasFrom = node.params["from"] != nil, hasTo = node.params["to"] != nil
        if hasFrom != hasTo { return [.missingParam(node: node.id, name: hasFrom ? "to" : "from")] }
        if let from = node.int("from"), from == node.int("to") { return [.badParam(node: node.id, name: "to")] }
        return []
    }

    private static func behaviorIssues(_ node: Node, scope: Flow.Scope) -> [FlowIssue] {
        guard let raw = node.choice("behavior"), let behavior = StateBehavior(rawValue: raw) else { return [] }
        var out: [FlowIssue] = []
        if !behavior.scopes.contains(scope) { out.append(.wrongScope(node: node.id)) }
        switch behavior {
        case .hold:
            if node.duration("after") == nil { out.append(.missingParam(node: node.id, name: "after")) }
        case .remember, .remindLater, .escalate:
            if node.duration("delay") == nil { out.append(.missingParam(node: node.id, name: "delay")) }
        case .none, .mute:
            break
        }
        return out
    }

    /// A walk stops when it enters a state, so only a cycle that never passes through a state can
    /// run forever. Edges out of state nodes are therefore left out of the check.
    private static func hasCycle(_ flow: Flow, catalog: Catalog) -> Bool {
        let resting = Set(flow.nodes.filter { catalog[$0.kind]?.category == .state }.map(\.id))
        var next: [UUID: [UUID]] = [:]
        for edge in flow.edges where !resting.contains(edge.from) { next[edge.from, default: []].append(edge.to) }
        var visiting = Set<UUID>(), done = Set<UUID>()
        func visit(_ id: UUID) -> Bool {
            if done.contains(id) { return false }
            if !visiting.insert(id).inserted { return true }
            for target in next[id] ?? [] where visit(target) { return true }
            visiting.remove(id)
            done.insert(id)
            return false
        }
        return flow.nodes.contains { visit($0.id) }
    }
}
