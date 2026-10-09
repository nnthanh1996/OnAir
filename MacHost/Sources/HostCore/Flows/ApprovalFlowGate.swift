import Foundation
import OnAirFlow
import OnAirKit

/// Lets an enabled approval flow answer a prompt before it reaches the watch.
///
/// Fails closed: it returns nil (ask the watch) unless a flow clearly decided and the prompt has
/// the matching option. High-risk prompts are never auto-allowed, because the watch demands a
/// hold-to-confirm for them.
@MainActor
public struct ApprovalFlowGate {
    private static let allowIDs = ["allow-once", "approve"]
    private static let denyIDs = ["deny"]

    let runner: FlowRunner

    public init(runner: FlowRunner) { self.runner = runner }

    public func decide(_ prompt: Prompt) -> Option? {
        // The voice desk's own Mac-action cards (source "agent") are answered only by the asker: an
        // interceptor answer would run the action despite the spoken answer, or cancel it before Siri asks.
        guard prompt.source != "agent" else { return nil }
        let event = FlowEvent(
            scope: .approval, source: FeedEngine.source(forPrompt: prompt.source).rawValue,
            app: prompt.app?.name, risk: prompt.risk.rawValue,
            text: prompt.title + "\n" + (prompt.body ?? ""))
        let itemID = FeedEngine.promptItemID(prompt.id)
        guard let decision = runner.decide(event, itemID: itemID) else { return nil }
        for action in decision.outcome.actions {
            switch action.kind {
            case "action.autoAllow":
                guard prompt.risk != .high else { return nil }
                return answered(option(in: prompt, ids: Self.allowIDs), itemID)
            case "action.autoDeny":
                return answered(option(in: prompt, ids: Self.denyIDs), itemID)
            case "action.askOnWatch":
                return nil
            default:
                continue
            }
        }
        return nil
    }

    /// An answered prompt never reaches the watch, so a state the flow parked for it would be orphaned.
    private func answered(_ option: Option?, _ itemID: String) -> Option? {
        if option != nil { runner.states.clear(itemID) }
        return option
    }

    private func option(in prompt: Prompt, ids: [String]) -> Option? {
        ids.lazy.compactMap { id in prompt.options.first { $0.id == id } }.first
    }
}
