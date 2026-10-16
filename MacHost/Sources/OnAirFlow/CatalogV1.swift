import Foundation

extension Catalog {
    static let urgencyLevels = ["urgent", "high", "normal", "low"]
    static let riskLevels = ["low", "medium", "high"]
    static let sources = ["macApp", "terminal", "claudeCode", "otherAgent"]
    static let behaviors = ["none", "hold", "mute", "remember", "remindLater", "escalate"]
    /// Conditions added in rounds 1 and 3; the link picker marks them NEW.
    public static let newKindIDs: Set<String> = ["cond.repeated", "cond.command", "cond.answered", "cond.mac", "cond.watch"]
    private static let yesNo = ["yes", "no"]
    private static let both: Set<Flow.Scope> = [.feed, .approval]

    /// The node kinds that ship with OnAir. New capabilities are new entries here.
    public static let v1 = Catalog([
        NodeKind(id: "trigger.notification", title: "Notification arrived", category: .trigger,
                 scopes: [.feed], ports: ["next"]),
        NodeKind(id: "trigger.approval", title: "Approval requested", category: .trigger,
                 scopes: [.approval], ports: ["next"]),

        NodeKind(id: "cond.app", title: "App is", category: .condition, scopes: both,
                 params: [ParamSpec("app", .string)], ports: yesNo),
        NodeKind(id: "cond.source", title: "Source is", category: .condition, scopes: both,
                 params: [ParamSpec("source", .choice, choices: sources)], ports: yesNo),
        NodeKind(id: "cond.sender", title: "Sender contains", category: .condition, scopes: [.feed],
                 params: [ParamSpec("sender", .string)], ports: yesNo),
        NodeKind(id: "cond.urgency", title: "Urgency is at least", category: .condition, scopes: [.feed],
                 params: [ParamSpec("atLeast", .choice, choices: urgencyLevels)], ports: yesNo),
        NodeKind(id: "cond.risk", title: "Risk is at most", category: .condition, scopes: [.approval],
                 params: [ParamSpec("atMost", .choice, choices: riskLevels)], ports: yesNo),
        NodeKind(id: "cond.time", title: "Time window", category: .condition, scopes: both,
                 params: [ParamSpec("from", .int, required: false, range: 0...23),
                          ParamSpec("to", .int, required: false, range: 0...23),
                          ParamSpec("days", .list, choices: TimeWindow.dayNames, required: false)],
                 ports: yesNo),
        NodeKind(id: "cond.keyword", title: "Text has a word", category: .condition, scopes: both,
                 params: [ParamSpec("words", .list)], ports: yesNo),
        NodeKind(id: "cond.repeated", title: "Repeated", category: .condition, scopes: both,
                 params: [ParamSpec("count", .int, range: 2...20),
                          ParamSpec("within", .duration, seconds: 60...86_400),
                          ParamSpec("by", .choice, choices: ["app", "sender"])], ports: yesNo),
        NodeKind(id: "cond.command", title: "Command contains", category: .condition, scopes: [.approval],
                 params: [ParamSpec("words", .list)], ports: yesNo),
        NodeKind(id: "cond.answered", title: "Answered before", category: .condition, scopes: [.approval],
                 params: [ParamSpec("within", .duration, seconds: 60...7_200),
                          ParamSpec("answer", .choice, choices: ["allow", "deny", "any"])], ports: yesNo),
        NodeKind(id: "cond.mac", title: "Mac is", category: .condition, scopes: both,
                 params: [ParamSpec("state", .choice, choices: MacCondition.State.allCases.map(\.rawValue)),
                          ParamSpec("minutes", .int, required: false, range: MacCondition.minutesRange)],
                 ports: yesNo),
        NodeKind(id: "cond.watch", title: "Watch is", category: .condition, scopes: both,
                 params: [ParamSpec("state", .choice, choices: WatchCondition.State.allCases.map(\.rawValue))],
                 ports: yesNo),

        NodeKind(id: KindID.state, title: "State", category: .state, scopes: both,
                 params: [ParamSpec("name", .string), ParamSpec("after", .duration, required: false, seconds: 60...86_400),
                          ParamSpec("behavior", .choice, choices: behaviors, required: false),
                          ParamSpec("delay", .duration, required: false, seconds: 60...86_400),
                          ParamSpec("escalateTo", .choice, choices: ["watch", "iphone"], required: false)],
                 ports: ["next", "timeout"]),
        NodeKind(id: KindID.any, title: "Any state", category: .state, scopes: both, ports: ["next"]),

        NodeKind(id: "action.setUrgency", title: "Set urgency", category: .action, scopes: [.feed],
                 params: [ParamSpec("level", .choice, choices: urgencyLevels)], ports: ["next"]),
        NodeKind(id: "action.pin", title: "Pin", category: .action, scopes: [.feed], ports: ["next"]),
        NodeKind(id: "action.mute", title: "Mute", category: .action, scopes: [.feed], ports: ["next"]),
        NodeKind(id: "action.autoAllow", title: "Auto-allow", category: .action, scopes: [.approval],
                 ports: ["next"], risk: .risky),
        NodeKind(id: "action.autoDeny", title: "Auto-deny", category: .action, scopes: [.approval],
                 ports: ["next"], risk: .risky),
        NodeKind(id: "action.askOnWatch", title: "Ask on watch", category: .action, scopes: [.approval],
                 ports: ["next"]),
    ])
}
