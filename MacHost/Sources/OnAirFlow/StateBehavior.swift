import Foundation

/// What a state does when an item arrives. The engine ignores it; the host applies it.
public enum StateBehavior: String, CaseIterable, Sendable {
    case none, hold, mute, remember, remindLater, escalate

    public var scopes: Set<Flow.Scope> {
        switch self {
        case .none: [.feed, .approval]
        case .hold, .mute: [.feed]
        case .remember, .remindLater, .escalate: [.approval]
        }
    }

    public static func of(_ node: Node) -> StateBehavior {
        node.choice("behavior").flatMap(StateBehavior.init(rawValue:)) ?? .none
    }
}
