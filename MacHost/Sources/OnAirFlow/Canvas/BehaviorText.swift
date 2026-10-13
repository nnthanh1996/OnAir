import Foundation

/// Words for a state's behavior: card badge and summary, menu, explanation, dry-run note.
public enum BehaviorText {
    public static func badge(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .none: nil
        case .hold: "HOLD"
        case .mute: "MUTE"
        case .remember: "REMEMBER"
        case .remindLater: "REMIND"
        case .escalate: "ESCALATE"
        }
    }

    public static func summary(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .none: nil
        case .hold: node.duration("after").map { "Hold \(Inspector.format(.duration($0))), then one summary" }
        case .mute: "Mute"
        case .remember: node.duration("delay").map { "Remember my answer \(Inspector.format(.duration($0)))" }
        case .remindLater: node.duration("delay").map { "Remind after \(Inspector.format(.duration($0)))" }
        case .escalate: node.duration("delay").map { "Escalate after \(Inspector.format(.duration($0)))" }
        }
    }

    public static func note(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .hold: node.duration("after").map { "Held; digest in \(Inspector.format(.duration($0)))" }
        case .remindLater: node.duration("delay").map { "Would remind after \(Inspector.format(.duration($0)))" }
        case .escalate: node.duration("delay").map { "Would escalate after \(Inspector.format(.duration($0)))" }
        case .remember: node.duration("delay").map { "Would remember your answer for \(Inspector.format(.duration($0)))" }
        case .mute: "Would be muted"
        case .none: nil
        }
    }

    public static func title(_ b: StateBehavior) -> String {
        switch b {
        case .none: "Nothing"
        case .hold: "Hold and summarize"
        case .mute: "Mute"
        case .remember: "Remember my answer"
        case .remindLater: "Remind later"
        case .escalate: "Escalate"
        }
    }

    public static func explanation(_ b: StateBehavior) -> String {
        switch b {
        case .none: "The item just rests in this state."
        case .hold: "Keeps items off the feed, then shows one summary with counts only."
        case .mute: "Drops the item, like the Mute action."
        case .remember: "Remembers what you answer on the watch, so a rule can reuse it."
        case .remindLater: "Shows the request on the watch again if it is still waiting."
        case .escalate: "Repeats the alert if it is still waiting."
        }
    }

    public static func options(for scope: Flow.Scope) -> [StateBehavior] {
        StateBehavior.allCases.filter { $0.scopes.contains(scope) }
    }
}
