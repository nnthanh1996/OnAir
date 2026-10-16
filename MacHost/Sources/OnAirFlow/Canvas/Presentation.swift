import Foundation

/// The color family of a block. The UI maps each to a color; `risky` marks blocks that can act
/// without asking.
public enum Tint: Equatable, Sendable { case trigger, condition, state, action, risky }

extension NodeKind {
    public var tint: Tint {
        if risk == .risky { return .risky }
        switch category {
        case .trigger: return .trigger
        case .condition: return .condition
        case .state: return .state
        case .action: return .action
        }
    }
}

public struct PaletteSection: Equatable, Sendable {
    public let category: Category
    public let title: String
    public let kinds: [NodeKind]
}

public enum Palette {
    /// What the user can add to a flow of `scope`. The trigger is not listed: it is made with the
    /// flow and a flow has exactly one. Safe kinds come before risky ones.
    public static func sections(for scope: Flow.Scope, catalog: Catalog) -> [PaletteSection] {
        let order: [(Category, String)] = [(.condition, "Conditions"), (.state, "States"), (.action, "Actions")]
        return order.compactMap { category, title in
            let kinds = catalog.kinds.filter { $0.category == category && $0.scopes.contains(scope) }
            guard !kinds.isEmpty else { return nil }
            let sorted = kinds.filter { $0.risk == .safe } + kinds.filter { $0.risk == .risky }
            return PaletteSection(category: category, title: title, kinds: sorted)
        }
    }
}

/// The text on a link's chip.
public enum LinkCaption {
    public static func text(for link: Link, in flow: Flow, catalog: Catalog) -> String {
        if let rule = link.rule, let kind = catalog[rule.kind] {
            if let special = special(rule) { return "IF \(special)" }
            let values = Inspector.valueText(for: rule, kind: kind)
            let body = values.isEmpty ? kind.title : "\(kind.title) \(values)"
            return kind.category == .condition ? "IF \(body)" : body
        }
        if link.port == "timeout", let after = flow.node(link.from)?.duration("after") {
            return "Time passed · " + Inspector.format(.duration(after))
        }
        return "Choose…"
    }

    private static func special(_ rule: Node) -> String? {
        switch rule.kind {
        case "cond.repeated":
            guard let n = rule.int("count"), let w = rule.duration("within") else { return "Repeated" }
            return "Repeated · \(n) in \(Inspector.format(.duration(w)))"
        case "cond.command":
            guard let words = rule.list("words"), !words.isEmpty else { return "Command contains" }
            return "Command contains " + words.map { "'\($0)'" }.joined(separator: ", ")
        case "cond.answered":
            guard let w = rule.duration("within") else { return "Answered before" }
            return "Answered before · \(Inspector.format(.duration(w)))"
        case KindID.time:
            return TimeWindow(rule).map { "Time window · \($0.caption)" }
        case KindID.mac:
            return MacCondition(rule)?.caption
        case KindID.watch:
            return WatchCondition(rule)?.caption
        default: return nil
        }
    }
}
