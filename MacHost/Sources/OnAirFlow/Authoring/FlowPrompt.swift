import Foundation

extension Catalog {
    /// What a model may put in a rule. Triggers are left out: the scope fixes the trigger and the
    /// rule starts at the implicit block called `start`.
    public var authorableKinds: [NodeKind] { kinds.filter { $0.category != .trigger } }
}

/// What a model is told and asked. Built from the catalog and the user's sentence only: no
/// notification, sender or approval content is ever part of it.
public enum FlowPrompt {
    public static let maxRequestLength = 400

    /// The sentence to send, or nil when there is nothing to send.
    public static func cleaned(_ request: String) -> String? {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxRequestLength))
    }

    public static func instructions(catalog: Catalog = .v1) -> String {
        """
        You draw rules for OnAir, an app that handles notifications and approval requests. A rule is a \
        small flow chart. It starts at a block called "\(FlowSpec.startKey)". Every other block is one of the kinds \
        listed below. Conditions have outputs (usually yes and no); each output links to at most one \
        next block. Actions end a path.

        There are two scopes. Use "feed" for rules about notifications and "approval" for rules about \
        approval requests. Use only the kinds listed under the scope you choose.

        \(section("Notification rules (scope feed)", scope: .feed, catalog: catalog))

        \(section("Approval rules (scope approval)", scope: .approval, catalog: catalog))

        A State may have a behavior: hold and mute only in notification rules; remember, remindLater and \
        escalate only in approval rules. hold needs after; remember, remindLater and escalate need delay. \
        escalateTo is optional and only "watch" works for now. Repeated, Command contains and Answered \
        before are conditions; Answered before only checks a remembered answer, follow it with Auto-allow \
        or Auto-deny to answer.

        Time window checks the time the event happened. Set from and to together (hours 0-23; to is \
        not included), or leave both out for all day. days is optional; leave it out for every day. A \
        window that runs past midnight belongs to the day it starts on.

        Mac is checks whether the Mac is locked, idle or active. idle means no keyboard or mouse input \
        for at least minutes (1-120, default 5); active means input within the last minutes; a locked \
        Mac is neither idle nor active. Watch is checks whether a paired watch is online right now. If \
        OnAir could not tell, both take the no output.

        How to answer:
        - Give the rule a short name.
        - Give each block a short unique key such as a, b, c. Never use the key "\(FlowSpec.startKey)" for a block.
        - Write every setting as text: a whole number as digits, a list as words separated by commas, \
        a duration as a number of seconds.
        - Link "\(FlowSpec.startKey)" to the first block. Link each output you use to the next block. Leave an output \
        unlinked to stop there.
        - Nothing may link into the "Any state" block (state.any) or into "\(FlowSpec.startKey)".
        - Use only what the user asked for. Never add blocks that act without asking unless the user \
        clearly asked for them.
        - If nothing in the list fits the request, return no blocks.
        """
    }

    private static func section(_ title: String, scope: Flow.Scope, catalog: Catalog) -> String {
        let lines = catalog.authorableKinds.filter { $0.scopes.contains(scope) }.map(line)
        return title + ":\n" + lines.joined(separator: "\n")
    }

    private static func line(_ kind: NodeKind) -> String {
        let settings = kind.params.isEmpty ? "none" : kind.params.map(setting).joined(separator: ", ")
        var text = "- \(kind.id): \(kind.title). Settings: \(settings). Outputs: \(kind.ports.joined(separator: ", "))."
        if kind.risk == .risky { text += " This acts without asking the user." }
        return text
    }

    private static func setting(_ spec: ParamSpec) -> String {
        let type: String = switch spec.type {
        case .string: "text"
        case .int: spec.range.map { "whole number \($0.lowerBound)-\($0.upperBound)" } ?? "whole number"
        case .bool: "yes or no"
        case .choice: "one of " + spec.choices.joined(separator: ", ")
        case .list: spec.choices.isEmpty ? "words separated by commas" : "some of " + spec.choices.joined(separator: ", ") + " separated by commas"
        case .duration: spec.durationRange.map { "seconds, \(Int($0.lowerBound)) to \(Int($0.upperBound))" } ?? "seconds"
        }
        return "\(spec.name) (\(type)\(spec.required ? "" : ", optional"))"
    }
}
