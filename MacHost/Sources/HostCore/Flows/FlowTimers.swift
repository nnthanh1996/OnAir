import Foundation
import OnAirFlow

/// The one scheduler for state timers: a state's `after` (the "Time passed" link, which had no
/// caller before) and the `delay` of remind-later / escalate. No per-item `Timer`; it sleeps until
/// the next deadline. Tracked items, events included, live in memory only, so a restart drops
/// them and their timers are not re-armed.
@MainActor
public final class FlowTimers {
    private struct Tracked {
        var flow: UUID
        var node: UUID
        var event: FlowEvent
        var since: Date
        var advanced = false
        var behaved = false
    }

    private let runner: FlowRunner
    private let now: () -> Date
    private var tracked: [String: Tracked] = [:]
    private var wake: Task<Void, Never>?

    /// True while the prompt behind `itemID` still waits for an answer.
    public var isPending: (String) -> Bool = { _ in false }
    /// A state's `after` passed; the decision is what its `timeout` link led to (nil: nothing).
    public var onAdvance: (String, FlowRunner.Decision?) -> Void = { _, _ in }
    /// A remind-later / escalate `delay` passed while the prompt was still pending.
    public var onDue: (String, StateBehavior, Node) -> Void = { _, _, _ in }

    public init(runner: FlowRunner, now: @escaping () -> Date = { .now }) {
        self.runner = runner
        self.now = now
    }

    /// Starts watching `itemID`, which just entered `node`. Replaces anything tracked for it.
    public func track(itemID: String, flow: UUID, node: UUID, event: FlowEvent) {
        tracked[itemID] = Tracked(flow: flow, node: node, event: event, since: now())
        schedule()
    }

    /// Runs everything that is due. Safe to call at any time, e.g. on wake from sleep.
    public func tick() {
        let t = now()
        for (id, snapshot) in tracked {
            // Left the state (answered, cleared, moved on) or the flow is gone: stop watching.
            guard let entry = runner.states.entry(for: id), entry.flow == snapshot.flow, entry.node == snapshot.node,
                  let node = runner.store.flows.first(where: { $0.id == snapshot.flow })?.node(snapshot.node)
            else { tracked[id] = nil; continue }
            var item = snapshot
            let behavior = StateBehavior.of(node)
            if !item.behaved, behavior == .remindLater || behavior == .escalate, let delay = node.duration("delay"),
               t >= item.since.addingTimeInterval(delay) {
                item.behaved = true
                tracked[id] = item
                if isPending(id) { onDue(id, behavior, node) }
            }
            if !item.advanced, let after = node.duration("after"), t >= item.since.addingTimeInterval(after) {
                // Dropped before advancing, so an item that lands in a new state can be tracked again.
                tracked[id] = nil
                // Measured from the same start as the deadline, so the engine's own `after` check agrees.
                let elapsed = t.timeIntervalSince(item.since)
                onAdvance(id, runner.advance(itemID: id, event: item.event, elapsed: elapsed))
            } else if tracked[id] != nil {
                tracked[id] = item
            }
        }
        schedule()
    }

    /// Sleeps until the earliest deadline that has not fired yet.
    private func schedule() {
        wake?.cancel()
        wake = nil
        let deadlines = tracked.values.flatMap { item -> [Date] in
            guard let node = runner.store.flows.first(where: { $0.id == item.flow })?.node(item.node) else { return [] }
            var out: [Date] = []
            if !item.advanced, let after = node.duration("after") { out.append(item.since.addingTimeInterval(after)) }
            let behavior = StateBehavior.of(node)
            if !item.behaved, behavior == .remindLater || behavior == .escalate, let delay = node.duration("delay") {
                out.append(item.since.addingTimeInterval(delay))
            }
            return out
        }
        guard let next = deadlines.min() else { return }
        let wait = max(0.5, next.timeIntervalSince(now()))
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.tick() }
        }
    }
}
