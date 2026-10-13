import Foundation
import OnAirFlow
import OnAirKit
import os

/// Applies what a state does when an item arrives and when its timer fires. The engine only
/// reports which state an item entered; this is where that turns into effects. Mute and hold on
/// arrival happen in `FeedEngine.applyFlows`; everything timed, remembered or released is here.
///
/// Privacy: logs carry no titles, bodies or commands.
@MainActor
public final class StateBehaviors {
    private let runner: FlowRunner
    private let feed: FeedEngine
    private let memory: AnswerMemory
    private let pending: (String) -> Bool
    private let realert: (UUID) -> Void
    private let prompt: (UUID) -> Prompt?
    private let answer: (UUID, String) -> Void
    private weak var timers: FlowTimers?
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    /// `pending` says whether the prompt behind an item id still waits for an answer; `realert`
    /// shows a pending prompt again (the host passes `PromptHub.realert`).
    public init(runner: FlowRunner, feed: FeedEngine, memory: AnswerMemory,
                pending: @escaping (String) -> Bool, realert: @escaping (UUID) -> Void,
                prompt: @escaping (UUID) -> Prompt? = { _ in nil },
                answer: @escaping (UUID, String) -> Void = { _, _ in }) {
        self.prompt = prompt
        self.answer = answer
        self.runner = runner
        self.feed = feed
        self.memory = memory
        self.pending = pending
        self.realert = realert
    }

    /// Hooks the runner and the timers together. Call once at start-up.
    public func wire(timers: FlowTimers) {
        self.timers = timers
        runner.onEntered = { [weak timers] decision, itemID, event in
            guard let node = decision.enteredState else { return }
            let behavior = StateBehavior.of(node)
            if node.duration("after") != nil || behavior == .remindLater || behavior == .escalate {
                timers?.track(itemID: itemID, flow: decision.flow.id, node: node.id, event: event)
            }
        }
        timers.isPending = { [weak self] in self?.pending($0) ?? false }
        timers.onAdvance = { [weak self] itemID, decision in self?.advanced(itemID, decision) }
        timers.onDue = { [weak self] itemID, behavior, node in self?.due(itemID, behavior, node) }
    }

    /// A state's `after` passed. For a hold: one digest for the whole group, then the timeout
    /// link's actions on that digest. The first member's timer releases the whole group; the
    /// others then find nothing held and do nothing.
    private func advanced(_ itemID: String, _ decision: FlowRunner.Decision?) {
        guard let group = feed.held.group(of: itemID) else {
            if let decision { appliedTimed(itemID, decision) }
            return
        }
        let ids = feed.held.itemIDs(in: group)
        let items = feed.held.release(group: group)
        // The digest stands for these items now; none of them rests in the flow any more.
        for id in ids { runner.states.clear(id) }
        guard !items.isEmpty else { return }
        var digest = feed.digest(of: items)
        if let decision {
            // A mute on the timeout link drops the digest, as it would any feed item.
            guard let adjusted = FeedFlowStage.apply(decision.outcome.actions, to: digest, flowName: decision.flow.name)
            else { return }
            digest = adjusted
        }
        feed.addDigest(digest)
    }

    /// "Time passed" on an item that is not held. Feed: its actions apply to the item on the feed.
    /// Approval: Auto-allow / Auto-deny answer the prompt if it still waits; a high-risk prompt is
    /// never auto-allowed. Anything else leaves the prompt for the watch.
    private func appliedTimed(_ itemID: String, _ decision: FlowRunner.Decision) {
        let actions = decision.outcome.actions
        guard !actions.isEmpty else { return }
        guard itemID.hasPrefix("prompt:") else {
            feed.applyTimed(actions, to: itemID, flowName: decision.flow.name)
            return
        }
        guard pending(itemID), let id = UUID(uuidString: String(itemID.dropFirst("prompt:".count))),
              let prompt = prompt(id) else { return }
        for action in actions {
            let ids: [String]
            switch action.kind {
            case "action.autoAllow":
                guard prompt.risk != .high else { return }
                ids = ApprovalFlowGate.allowIDs
            case "action.autoDeny": ids = ApprovalFlowGate.denyIDs
            case "action.askOnWatch": return
            default: continue
            }
            guard let option = ids.lazy.compactMap({ i in prompt.options.first { $0.id == i } }).first else { return }
            runner.states.clear(itemID)
            answer(id, option.id)
            return
        }
    }

    /// Remind later and escalate: show the still-pending prompt again, once.
    private func due(_ itemID: String, _ behavior: StateBehavior, _ node: Node) {
        let prefix = "prompt:"
        guard itemID.hasPrefix(prefix), let id = UUID(uuidString: String(itemID.dropFirst(prefix.count))),
              let entry = runner.states.entry(for: itemID),
              runner.store.enabled(.approval).contains(where: { $0.id == entry.flow })
        else { return } // a disabled or deleted flow reminds no one
        if behavior == .escalate, node.choice("escalateTo") == "iphone" {
            Self.log.notice("escalate to iPhone needs push setup; repeating on the watch")
        }
        realert(id)
    }

    /// The user answered a prompt on the watch (`PromptHub.onWatchAnswer`). Recorded only if the
    /// prompt rests in a Remember state, is not high risk, and the answer is a plain allow or deny.
    /// Mac panel, Approvals, Siri and rule answers (Auto-allow / Auto-deny) never come through here.
    public func userAnswered(_ prompt: Prompt, option: Option) {
        guard prompt.risk != .high, let answer = ApprovalFlowGate.answerKind(of: option),
              let entry = runner.states.entry(for: FeedEngine.promptItemID(prompt.id)),
              let node = runner.store.enabled(.approval).first(where: { $0.id == entry.flow })?.node(entry.node),
              StateBehavior.of(node) == .remember, let ttl = node.duration("delay")
        else { return }
        memory.remember(app: prompt.app?.name, command: ApprovalFlowGate.command(of: prompt), answer: answer, ttl: ttl)
    }

    /// A flow was edited, disabled or deleted: release what it held, so nothing is lost, and let
    /// the timers drop what no longer applies.
    public func flowChanged(_ id: UUID) {
        feed.releaseHeld(flow: id)
        timers?.tick()
    }

    /// The app is quitting: everything held goes on the feed and is published now.
    public func quit() {
        feed.releaseHeld(flow: nil)
        feed.flushPendingPublish()
    }
}
