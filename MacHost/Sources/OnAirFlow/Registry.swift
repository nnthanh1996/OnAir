import Foundation

public enum Category: String, Codable, Sendable { case trigger, condition, state, action }

/// Risky kinds can act without asking the user (auto-allow, auto-deny). A flow containing one is
/// enabled only after an explicit confirm on the Mac.
public enum NodeRisk: String, Codable, Sendable { case safe, risky }

public enum KindID {
    public static let state = "state.named"
    public static let any = "state.any"
    public static let time = "cond.time"
    public static let mac = "cond.mac"
    public static let watch = "cond.watch"
}

public struct ParamSpec: Sendable, Equatable {
    public var name: String
    public var type: ParamType
    /// For `.choice`: the allowed values.
    public var choices: [String]
    public var required: Bool
    /// For `.int`.
    public var range: ClosedRange<Int>?
    /// For `.duration`: the allowed seconds. Without one any positive finite value is allowed.
    public var durationRange: ClosedRange<TimeInterval>?

    public init(_ name: String, _ type: ParamType, choices: [String] = [], required: Bool = true,
                range: ClosedRange<Int>? = nil, seconds: ClosedRange<TimeInterval>? = nil) {
        self.name = name; self.type = type; self.choices = choices; self.required = required
        self.range = range; self.durationRange = seconds
    }

    public func accepts(_ value: Param) -> Bool {
        switch (type, value) {
        case (.string, .string(let s)): !s.isEmpty
        case (.int, .int(let i)): range?.contains(i) ?? true
        case (.bool, .bool): true
        case (.choice, .choice(let c)): choices.contains(c)
        case (.list, .list(let l)):
            // A list with `choices` (the Time window's days) holds each choice at most once.
            !l.isEmpty && (choices.isEmpty || (l.allSatisfy(choices.contains) && Set(l).count == l.count))
        case (.duration, .duration(let d)): d.isFinite && d > 0 && (durationRange?.contains(d) ?? true)
        default: false
        }
    }
}

public struct NodeKind: Sendable, Equatable {
    public var id: String
    public var title: String
    public var category: Category
    public var scopes: Set<Flow.Scope>
    public var params: [ParamSpec]
    /// Output ports, in display order.
    public var ports: [String]
    public var risk: NodeRisk

    public init(id: String, title: String, category: Category, scopes: Set<Flow.Scope>,
                params: [ParamSpec] = [], ports: [String], risk: NodeRisk = .safe) {
        self.id = id; self.title = title; self.category = category; self.scopes = scopes
        self.params = params; self.ports = ports; self.risk = risk
    }
}

/// The set of node kinds a flow may use. The editor's palette, the validator and the AI's schema
/// are all derived from one `Catalog`.
public struct Catalog: Sendable {
    public let kinds: [NodeKind]
    private let byID: [String: NodeKind]

    public init(_ kinds: [NodeKind]) {
        self.kinds = kinds
        self.byID = Dictionary(uniqueKeysWithValues: kinds.map { ($0.id, $0) })
    }

    public subscript(_ id: String) -> NodeKind? { byID[id] }
}
