import Foundation

/// One editable setting of a block, derived from the kind's `ParamSpec`.
public struct InspectorField: Equatable, Sendable {
    public enum Control: Equatable, Sendable {
        case text
        case number(ClosedRange<Int>?)
        case toggle
        case picker([String])
        case tags
        case duration
    }

    public let name: String
    public let label: String
    public let control: Control
    public let required: Bool
}

/// Describes blocks for people. The same schema drives the form, the card summary and the
/// dry-run text, so a new node kind needs no UI code.
public enum Inspector {
    public static func fields(for kind: NodeKind) -> [InspectorField] {
        kind.params.map { spec in
            let control: InspectorField.Control = switch spec.type {
            case .string: .text
            case .int: .number(spec.range)
            case .bool: .toggle
            case .choice: .picker(spec.choices)
            case .list: .tags
            case .duration: .duration
            }
            return InspectorField(name: spec.name, label: label(spec.name), control: control, required: spec.required)
        }
    }

    /// "atMost" → "At most".
    public static func label(_ name: String) -> String {
        var words = ""
        for ch in name {
            if ch.isUppercase, !words.isEmpty { words += " " }
            words += ch.lowercased()
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// What a freshly added block starts with, so it is usable at once where a sensible value
    /// exists. Free text and word lists have none, so the block shows "required" until filled in.
    public static func defaultValue(for spec: ParamSpec) -> Param? {
        switch spec.type {
        case .choice: spec.choices.first.map(Param.choice)
        case .bool: .bool(false)
        case .int: .int(spec.range?.lowerBound ?? 0)
        case .duration: .duration(60)
        case .string, .list: nil
        }
    }

    /// "From: 22 · To: 7": the block's settings on one line. Empty when it has none.
    public static func summary(for node: Node, kind: NodeKind) -> String {
        if kind.id == KindID.time, let window = TimeWindow(node) { return window.caption }
        if kind.id == KindID.mac, let mac = MacCondition(node) { return mac.caption }
        if kind.id == KindID.watch, let watch = WatchCondition(node) { return watch.caption }
        return kind.params.compactMap { spec in
            node.params[spec.name].map { "\(label(spec.name)): \(format($0))" }
        }.joined(separator: " · ")
    }

    /// "Claude code": just the values, for a link chip. Empty when the block has no settings.
    public static func valueText(for node: Node, kind: NodeKind) -> String {
        kind.params.compactMap { spec in
            node.params[spec.name].map { value in
                if case .choice(let c) = value { return label(c) }
                return format(value)
            }
        }.joined(separator: " ")
    }

    /// "Set urgency · Level: urgent": an action as the dry run and the enable sheet show it.
    public static func describe(_ action: ActionInvocation, catalog: Catalog) -> String {
        guard let kind = catalog[action.kind] else { return action.kind }
        let detail = summary(for: Node(kind: action.kind, params: action.params), kind: kind)
        return detail.isEmpty ? kind.title : "\(kind.title) · \(detail)"
    }

    static func format(_ value: Param) -> String {
        switch value {
        case .string(let s), .choice(let s): s
        case .int(let i): "\(i)"
        case .bool(let b): b ? "yes" : "no"
        case .list(let l): l.joined(separator: ", ")
        case .duration(let d): d >= 60 ? "\(Int(d / 60)) min" : "\(Int(d)) s"
        }
    }
}
