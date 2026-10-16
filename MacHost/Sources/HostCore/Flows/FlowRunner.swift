import Foundation
import OnAirFlow
import os

/// Picks the first enabled flow of the event's scope that decides something, and remembers any
/// state it put the item in. Anything it can't run (an invalid flow) is skipped, so a bad flow can
/// only ever mean "no match", never a wrong action.
@MainActor
public final class FlowRunner {
    public struct Decision: Sendable {
        public var flow: Flow
        public var outcome: Outcome
        /// The state the item entered, if the outcome put it in one.
        public var enteredState: Node? { outcome.newState.flatMap { flow.node($0) } }
        /// What that state does when an item arrives (`.none` without a state).
        public var behavior: StateBehavior { enteredState.map(StateBehavior.of) ?? .none }
    }

    public let store: FlowStore
    public let states: FlowStateStore
    private let engine: Engine
    /// What the engine may look back on (repeats, remembered answers). Empty until the host sets it.
    public var history: any FlowHistory = NoHistory()
    /// Counts every event after it was decided, so an event never counts itself.
    public var counter: RepeatCounter?
    /// Called when an item enters a state (from `decide` or `advance`), so timers can watch it.
    public var onEntered: ((Decision, String, FlowEvent) -> Void)?
    /// Reads what the Mac and the watch are doing, once per decision. Unset = unknown, so the
    /// Mac is / Watch is conditions take No.
    public var presence: (@MainActor () -> FlowPresence)?
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    public init(store: FlowStore, states: FlowStateStore, engine: Engine = Engine()) {
        self.store = store
        self.states = states
        self.engine = engine
    }

    /// A copy of `event` with the presence fields filled in for the engine. The original is what
    /// timers and the repeat counter see, so the fields are never stored.
    private func informed(_ event: FlowEvent) -> FlowEvent {
        guard let presence else { return event }
        let now = presence()
        var copy = event
        if copy.mac == nil { copy.mac = now.mac }
        if copy.watchConnected == nil { copy.watchConnected = now.watchConnected }
        return copy
    }

    public func decide(_ event: FlowEvent, itemID: String) -> Decision? {
        defer { counter?.record(event) }
        let informedEvent = informed(event)
        for flow in store.enabled(event.scope) {
            guard FlowValidator.validate(flow).isValid else {
                Self.log.error("skipping invalid flow \(flow.id.uuidString, privacy: .public)")
                continue
            }
            let entry = states.entry(for: itemID)
            let resting = entry?.flow == flow.id ? entry?.node : nil
            let outcome = engine.run(flow, event: informedEvent, state: resting, history: history)
            guard outcome.matched else { continue }
            if let node = outcome.newState {
                states.set(flow: flow.id, node: node, for: itemID)
            } else if resting != nil {
                states.clear(itemID) // the flow finished for this item
            }
            Self.log.debug("flow \(flow.id.uuidString, privacy: .public) matched with \(outcome.actions.count, privacy: .public) actions")
            let decision = Decision(flow: flow, outcome: outcome)
            if outcome.newState != nil { onEntered?(decision, itemID, event) }
            return decision
        }
        return nil
    }

    /// Follows the state's `timeout` link once `elapsed` has passed. The item leaves the state
    /// either way; if the link leads into another state, it rests there instead.
    public func advance(itemID: String, event: FlowEvent, elapsed: TimeInterval) -> Decision? {
        guard let entry = states.entry(for: itemID) else { return nil }
        guard let flow = store.enabled(event.scope).first(where: { $0.id == entry.flow }),
              FlowValidator.validate(flow).isValid else {
            states.clear(itemID) // the flow is gone, off or broken: nothing left to wait for
            return nil
        }
        let informedEvent = informed(event)
        let outcome = engine.advance(flow, state: entry.node, elapsed: elapsed, event: informedEvent, history: history)
        states.clear(itemID)
        guard outcome.matched else { return nil }
        let decision = Decision(flow: flow, outcome: outcome)
        if let node = outcome.newState {
            states.set(flow: flow.id, node: node, for: itemID)
            onEntered?(decision, itemID, event)
        }
        Self.log.debug("flow \(flow.id.uuidString, privacy: .public) timed out with \(outcome.actions.count, privacy: .public) actions")
        return decision
    }
}
