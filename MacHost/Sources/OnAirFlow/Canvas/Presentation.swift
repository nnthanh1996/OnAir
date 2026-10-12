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
