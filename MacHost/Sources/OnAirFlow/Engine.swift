import Foundation

/// What a flow reacts to. Plain values only. `text` is read by the keyword condition and nowhere
/// else; it is never stored, traced or logged.
public struct FlowEvent: Sendable, Equatable {
    public var scope: Flow.Scope
    /// `macApp`, `terminal`, `claudeCode` or `otherAgent`.
    public var source: String
    /// Display name, e.g. "Mail".
    public var app: String?
    public var bundleID: String?
    public var sender: String?
    /// `urgent`, `high`, `normal` or `low` (feed events).
    public var urgency: String?
    /// `low`, `medium` or `high` (approval events).
    public var risk: String?
    public var text: String
    /// The command line of a terminal approval; read only by the command condition.
    public var command: String?
    public var date: Date
    /// What the Mac was doing when the event arrived. Nil = not read (the Mac is block takes No).
    public var mac: MacPresence?
    /// Whether a paired watch was online. Nil = not read (the Watch is block takes No).
    public var watchConnected: Bool?

    public init(scope: Flow.Scope, source: String, app: String? = nil, bundleID: String? = nil,
                sender: String? = nil, urgency: String? = nil, risk: String? = nil,
                text: String = "", command: String? = nil, date: Date = Date(),
                mac: MacPresence? = nil, watchConnected: Bool? = nil) {
        self.scope = scope; self.source = source; self.app = app; self.bundleID = bundleID
        self.sender = sender; self.urgency = urgency; self.risk = risk; self.text = text; self.command = command; self.date = date
        self.mac = mac; self.watchConnected = watchConnected
    }
}

public struct ActionInvocation: Sendable, Equatable {
    public var kind: String
    public var params: [String: Param]
    public init(kind: String, params: [String: Param] = [:]) { self.kind = kind; self.params = params }
}

/// One node visited and the port taken out of it (nil for a state the run stopped in).
public struct TraceStep: Sendable, Equatable {
    public var node: UUID
    public var port: String?
    public init(node: UUID, port: String?) { self.node = node; self.port = port }
}

public struct Outcome: Sendable, Equatable {
    public var actions: [ActionInvocation] = []
    public var newState: UUID?
    public var trace: [TraceStep] = []
    /// The flow decided something: it produced an action or moved the item into a state.
    public var matched: Bool { !actions.isEmpty || newState != nil }
    public init() {}
}

/// Walks a flow. Pure: no I/O, no clock, no logging. The caller applies the `Outcome`.
public struct Engine: Sendable {
    /// A second guard against loops, next to the validator's cycle rule.
    public static let stepLimit = 64

    private let catalog: Catalog
    private let calendar: Calendar

    public init(catalog: Catalog = .v1, calendar: Calendar = .current) {
        self.catalog = catalog
        self.calendar = calendar
    }

    /// Runs `flow` for `event`. `state` is the state node the item is resting in, if any.
    public func run(_ flow: Flow, event: FlowEvent, state: UUID?, history: any FlowHistory = NoHistory()) -> Outcome {
        var out = Outcome()
        guard event.scope == flow.scope else { return out }
        if let state, let node = flow.node(state), catalog[node.kind]?.category == .state {
            let starts = [state] + flow.nodes.filter { $0.kind == KindID.any }.map(\.id)
            for start in starts {
                if !walk(flow, from: start, port: "next", event: event, history: history, into: &out) { return failClosed(out) }
                if out.matched { break }
            }
        } else if let trigger = flow.nodes.first(where: { catalog[$0.kind]?.category == .trigger }) {
            out.trace.append(TraceStep(node: trigger.id, port: "next"))
            if !walk(flow, from: trigger.id, port: "next", event: event, history: history, into: &out) { return failClosed(out) }
        }
        return out
    }

    /// Follows the `timeout` port of `state` once its `after` seconds have passed.
    public func advance(_ flow: Flow, state: UUID, elapsed: TimeInterval, event: FlowEvent,
                        history: any FlowHistory = NoHistory()) -> Outcome {
        var out = Outcome()
        guard event.scope == flow.scope, let node = flow.node(state), node.kind == KindID.state,
              let after = node.duration("after"), elapsed >= after
        else { return out }
        if !walk(flow, from: state, port: "timeout", event: event, history: history, into: &out) { return failClosed(out) }
        return out
    }

    /// A walk that did not end normally decides nothing: drop actions and state, keep the trace.
    private func failClosed(_ out: Outcome) -> Outcome {
        var failed = Outcome()
        failed.trace = out.trace
        return failed
    }

    /// Returns false when the walk ended abnormally (step limit, unknown or dangling node).
    private func walk(_ flow: Flow, from start: UUID, port startPort: String, event: FlowEvent,
                      history: any FlowHistory, into out: inout Outcome) -> Bool {
        var current = start
        var port = startPort
        for _ in 0..<Self.stepLimit {
            // Several links may leave one port. They are tried in order and the first that passes is
            // taken. A failing condition with a "no" wire decides (the branching shape); one without
            // lets the next link have its turn.
            var taken: (node: Node, kind: NodeKind, exit: String)?
            var failed: Node?
            for edge in flow.edges where edge.from == current && edge.port == port {
                guard let node = flow.node(edge.to), let kind = catalog[node.kind] else { return false }
                if kind.category == .condition {
                    if matches(node, event, history) { taken = (node, kind, "yes"); break }
                    if flow.edge(from: node.id, port: "no") != nil { taken = (node, kind, "no"); break }
                    failed = failed ?? node
                    continue
                }
                taken = (node, kind, "next")
                break
            }
            guard let (node, kind, exit) = taken else {
                if let failed { out.trace.append(TraceStep(node: failed.id, port: "no")) }
                return true // no link, or none passed: a normal end
            }
            switch kind.category {
            case .trigger, .condition:
                out.trace.append(TraceStep(node: node.id, port: exit))
            case .action:
                out.actions.append(ActionInvocation(kind: node.kind, params: node.params))
                out.trace.append(TraceStep(node: node.id, port: exit))
            case .state:
                out.newState = node.id
                out.trace.append(TraceStep(node: node.id, port: nil))
                return true
            }
            current = node.id
            port = exit
        }
        return false
    }

    private func matches(_ node: Node, _ event: FlowEvent, _ history: any FlowHistory) -> Bool {
        switch node.kind {
        case "cond.app":
            guard let want = node.string("app")?.lowercased(), !want.isEmpty else { return false }
            return [event.app, event.bundleID].contains { $0?.lowercased() == want }
        case "cond.source":
            return event.source == node.choice("source")
        case "cond.sender":
            guard let want = node.string("sender")?.lowercased(), !want.isEmpty, let sender = event.sender?.lowercased() else { return false }
            return sender.contains(want)
        case "cond.urgency":
            guard let level = node.choice("atLeast"), let want = Catalog.urgencyLevels.firstIndex(of: level),
                  let have = event.urgency.flatMap(Catalog.urgencyLevels.firstIndex(of:)) else { return false }
            return have <= want // the list runs urgent → low
        case "cond.risk":
            guard let level = node.choice("atMost"), let limit = Catalog.riskLevels.firstIndex(of: level),
                  let have = event.risk.flatMap(Catalog.riskLevels.firstIndex(of:)) else { return false }
            return have <= limit
        case "cond.time":
            return TimeWindow(node)?.matches(event.date, calendar: calendar) ?? false
        case KindID.mac:
            return MacCondition(node)?.matches(event.mac) ?? false
        case KindID.watch:
            return WatchCondition(node)?.matches(event.watchConnected) ?? false
        case "cond.keyword":
            guard let words = node.list("words") else { return false }
            let text = event.text.lowercased()
            return words.contains { !$0.isEmpty && text.contains($0.lowercased()) }
        case "cond.repeated":
            guard let count = node.int("count"), let within = node.duration("within"), let by = node.choice("by") else { return false }
            if by == "sender", event.scope == .approval || event.sender == nil { return false }
            return history.repeats(by: by, event: event, within: within) + 1 >= count
        case "cond.command":
            guard let words = node.list("words"), let command = event.command?.lowercased() else { return false }
            return words.contains { !$0.isEmpty && command.contains($0.lowercased()) }
        case "cond.answered":
            guard let within = node.duration("within"), let want = node.choice("answer"),
                  let have = history.answer(for: event, within: within) else { return false }
            return want == "any" || want == have
        default:
            return false
        }
    }
}
