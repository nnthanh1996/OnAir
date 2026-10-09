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
        let event = FlowEvent(
            scope: .approval, source: FeedEngine.source(forPrompt: prompt.source).rawValue,
            app: prompt.app?.name, risk: prompt.risk.rawValue,
            text: prompt.title + "\n" + (prompt.body ?? ""))
        guard let decision = runner.decide(event, itemID: FeedEngine.promptItemID(prompt.id)) else { return nil }
        for action in decision.outcome.actions {
            switch action.kind {
            case "action.autoAllow":
                guard prompt.risk != .high else { return nil }
                return option(in: prompt, ids: Self.allowIDs)
            case "action.autoDeny":
                return option(in: prompt, ids: Self.denyIDs)
            case "action.askOnWatch":
                return nil
            default:
                continue
            }
        }
        return nil
    }

    private func option(in prompt: Prompt, ids: [String]) -> Option? {
        ids.lazy.compactMap { id in prompt.options.first { $0.id == id } }.first
    }
}
