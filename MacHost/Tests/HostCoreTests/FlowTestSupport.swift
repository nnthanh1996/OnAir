import Foundation
import OnAirFlow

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

/// A scratch folder for one test.
func flowTestURL(_ name: String = "flows.json") -> URL {
    FileManager.default.temporaryDirectory.appending(path: "wc-flows-\(UUID().uuidString)/\(name)")
}

/// Removes the scratch folder made by `flowTestURL`, including any `.corrupt`/`.unsupported` copies.
func removeFlowTestDir(_ url: URL) {
    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
}

extension FlowBuilder {
    /// trigger.approval → cond.risk(atMost low): yes → auto-allow, no → ask on watch.
    static func quietApprovals(name: String = "Quiet", priority: Int = 0) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return b.flow(scope: .approval, name: name, priority: priority)
    }

    /// trigger.notification → mute.
    static func muteAll(name: String = "Mute", priority: Int = 0) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let m = b.add("action.mute")
        b.link(t, to: m)
        return b.flow(scope: .feed, name: name, priority: priority)
    }
}
