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
    }

    public let store: FlowStore
    public let states: FlowStateStore
    private let engine: Engine
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    public init(store: FlowStore, states: FlowStateStore, engine: Engine = Engine()) {
        self.store = store
        self.states = states
        self.engine = engine
    }

    public func decide(_ event: FlowEvent, itemID: String) -> Decision? {
        for flow in store.enabled(event.scope) {
            guard FlowValidator.validate(flow).isValid else {
                Self.log.error("skipping invalid flow \(flow.id.uuidString, privacy: .public)")
                continue
            }
            let entry = states.entry(for: itemID)
            let resting = entry?.flow == flow.id ? entry?.node : nil
            let outcome = engine.run(flow, event: event, state: resting)
            guard outcome.matched else { continue }
            if let node = outcome.newState {
                states.set(flow: flow.id, node: node, for: itemID)
            } else if resting != nil {
                states.clear(itemID) // the flow finished for this item
            }
            Self.log.debug("flow \(flow.id.uuidString, privacy: .public) matched with \(outcome.actions.count, privacy: .public) actions")
            return Decision(flow: flow, outcome: outcome)
        }
        return nil
    }
}
