import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowTimersTests {
    @MainActor final class Recorder {
        var pending: Set<String> = ["p1"]
        var advanced: [String] = []
        var decisions: [FlowRunner.Decision?] = []
        var due: [(String, StateBehavior)] = []
        var entered: [(String, UUID?)] = []
    }

    struct Setup {
        var timers: FlowTimers
        var runner: FlowRunner
        var flow: Flow
        var node: UUID
        var event: FlowEvent
        var rec: Recorder
        var url: URL
    }

    /// Same shape as `FlowRunnerTests.runner`: the state file sits next to the flows file.
    private func runner(_ flows: [Flow], clock: FlowClock? = nil) throws -> (FlowRunner, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        let stateURL = url.deletingLastPathComponent().appending(path: "flow-state.json")
        let states = clock.map { c in FlowStateStore(url: stateURL, now: { c.now }) } ?? FlowStateStore(url: stateURL)
        return (FlowRunner(store: store, states: states), url)
    }

    /// approval flow: trigger → state S (behavior, delay, after as given).
    private func stateFlow(_ params: [String: Param]) -> (Flow, UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("S")].merging(params) { $1 })
        b.link(t, "next", to: s)
        return (b.flow(scope: .approval), s)
    }

    private func setup(_ params: [String: Param], _ clock: FlowClock, timeout: Bool = false) throws -> Setup {
        var (flow, node) = stateFlow(params)
        if timeout {
            let ask = Node(id: UUID(), kind: "action.askOnWatch", params: [:], x: 0, y: 0)
            flow.nodes.append(ask)
            flow.edges.append(Edge(from: node, port: "timeout", to: ask.id))
        }
        let (runner, url) = try runner([flow], clock: clock)
        let timers = FlowTimers(runner: runner, now: { clock.now })
        let rec = Recorder()
        timers.isPending = { rec.pending.contains($0) }
        timers.onAdvance = { id, d in rec.advanced.append(id); rec.decisions.append(d) }
        timers.onDue = { id, behavior, _ in rec.due.append((id, behavior)) }
        let event = FlowEvent(scope: .approval, source: "terminal")
        runner.states.set(flow: flow.id, node: node, for: "p1")
        timers.track(itemID: "p1", flow: flow.id, node: node, event: event)
        return Setup(timers: timers, runner: runner, flow: flow, node: node, event: event, rec: rec, url: url)
    }

    @Test func stateTimerFiresAdvance() throws {
        let clock = FlowClock()
        let s = try setup(["after": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        s.timers.tick(); #expect(s.rec.advanced.isEmpty)
        clock.advance(301); s.timers.tick()
        #expect(s.rec.advanced == ["p1"])
        #expect(s.runner.states.entry(for: "p1") == nil)
        s.timers.tick(); #expect(s.rec.advanced == ["p1"]) // once
    }

    @Test func stateTimerFollowsTheTimeoutLink() throws {
        let clock = FlowClock()
        let s = try setup(["after": .duration(300)], clock, timeout: true)
        defer { removeFlowTestDir(s.url) }
        clock.advance(299); s.timers.tick(); #expect(s.rec.advanced.isEmpty)
        clock.advance(2); s.timers.tick()
        #expect(s.rec.decisions.count == 1)
        #expect(s.rec.decisions.first??.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        #expect(s.runner.states.entry(for: "p1") == nil)
    }

    @Test func remindFiresOnceWhilePending() throws {
        let clock = FlowClock()
        let s = try setup(["behavior": .choice("remindLater"), "delay": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        clock.advance(299); s.timers.tick(); #expect(s.rec.due.isEmpty)
        clock.advance(2); s.timers.tick()
        #expect(s.rec.due.count == 1)
        #expect(s.rec.due.first?.1 == .remindLater)
        clock.advance(600); s.timers.tick(); #expect(s.rec.due.count == 1)
    }

    @Test func escalateFiresWithItsBehavior() throws {
        let clock = FlowClock()
        let s = try setup(["behavior": .choice("escalate"), "delay": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        clock.advance(301); s.timers.tick()
        #expect(s.rec.due.map(\.1) == [.escalate])
    }

    @Test func remindSkipsAnsweredPrompt() throws {
        let clock = FlowClock()
        let s = try setup(["behavior": .choice("escalate"), "delay": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        s.rec.pending = [] // answered / expired / closed
        clock.advance(400); s.timers.tick()
        #expect(s.rec.due.isEmpty)
    }

    @Test func clearedStateCancelsTheTimer() throws {
        let clock = FlowClock()
        let s = try setup(["behavior": .choice("remindLater"), "delay": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        s.runner.states.clear("p1")
        clock.advance(400); s.timers.tick()
        #expect(s.rec.due.isEmpty)
    }

    @Test func movedStateCancelsTheTimer() throws {
        let clock = FlowClock()
        let s = try setup(["after": .duration(300)], clock)
        defer { removeFlowTestDir(s.url) }
        let trigger = s.flow.nodes.first { $0.kind == "trigger.approval" }!.id
        s.runner.states.set(flow: s.flow.id, node: trigger, for: "p1") // somewhere else now
        clock.advance(400); s.timers.tick()
        #expect(s.rec.advanced.isEmpty)
    }

    @Test func wakeCatchesUp() throws {
        let clock = FlowClock()
        let s = try setup(["behavior": .choice("remindLater"), "delay": .duration(300), "after": .duration(900)], clock)
        defer { removeFlowTestDir(s.url) }
        clock.advance(5 * 3600) // the Mac slept through both deadlines
        s.timers.tick()
        #expect(s.rec.due.count == 1)
        #expect(s.rec.advanced == ["p1"])
    }

    @Test func runnerAdvanceFollowsTimeoutAndClearsState() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("S"), "after": .duration(60)])
        let a = b.add("action.askOnWatch")
        b.link(t, "next", to: s); b.link(s, "timeout", to: a)
        let flow = b.flow(scope: .approval)
        let (runner, url) = try runner([flow])
        defer { removeFlowTestDir(url) }
        runner.states.set(flow: flow.id, node: s, for: "p1")
        let event = FlowEvent(scope: .approval, source: "terminal")
        let decision = runner.advance(itemID: "p1", event: event, elapsed: 61)
        #expect(decision?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        #expect(runner.states.entry(for: "p1") == nil)
        // No timeout link: nothing decided, state still cleared.
        runner.states.set(flow: flow.id, node: t, for: "p2")
        #expect(runner.advance(itemID: "p2", event: event, elapsed: 61) == nil)
        #expect(runner.states.entry(for: "p2") == nil)
    }

    @Test func runnerAdvanceIntoAnotherStateSetsItAndReportsEntry() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("S1"), "after": .duration(60)])
        let s2 = b.add(KindID.state, ["name": .string("S2"), "behavior": .choice("remindLater"), "delay": .duration(120)])
        b.link(t, "next", to: s1); b.link(s1, "timeout", to: s2)
        let flow = b.flow(scope: .approval)
        let (runner, url) = try runner([flow])
        defer { removeFlowTestDir(url) }
        let rec = Recorder()
        runner.onEntered = { d, id, _ in rec.entered.append((id, d.enteredState?.id)) }
        runner.states.set(flow: flow.id, node: s1, for: "p1")
        let decision = runner.advance(itemID: "p1", event: FlowEvent(scope: .approval, source: "terminal"), elapsed: 61)
        #expect(decision?.enteredState?.id == s2)
        #expect(decision?.behavior == .remindLater)
        #expect(runner.states.entry(for: "p1")?.node == s2)
        #expect(rec.entered.map(\.0) == ["p1"])
        #expect(rec.entered.first?.1 == s2)
    }

    @Test func decideReportsEnteredState() throws {
        let (flow, node) = stateFlow(["behavior": .choice("escalate"), "delay": .duration(300)])
        let (runner, url) = try runner([flow])
        defer { removeFlowTestDir(url) }
        let rec = Recorder()
        runner.onEntered = { d, id, _ in rec.entered.append((id, d.enteredState?.id)) }
        let decision = runner.decide(FlowEvent(scope: .approval, source: "terminal"), itemID: "p1")
        #expect(decision?.enteredState?.id == node)
        #expect(decision?.behavior == .escalate)
        #expect(rec.entered.map(\.0) == ["p1"])
    }

    @Test func runnerRecordsEventsAfterDecide() throws {
        let (flow, _) = stateFlow([:])
        let (runner, url) = try runner([flow])
        defer { removeFlowTestDir(url) }
        let counter = RepeatCounter()
        runner.counter = counter
        let event = FlowEvent(scope: .approval, source: "terminal", app: "T")
        #expect(counter.count(by: "app", event: event, within: 600) == 0)
        _ = runner.decide(event, itemID: "p1")
        #expect(counter.count(by: "app", event: event, within: 600) == 1)
    }

    @Test func runnerPassesHistoryToTheEngine() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.repeated", ["count": .int(2), "within": .duration(600), "by": .choice("app")])
        let a = b.add("action.autoDeny")
        b.link(t, to: c); b.link(c, "yes", to: a)
        let flow = b.flow(scope: .approval)
        let (runner, url) = try runner([flow])
        defer { removeFlowTestDir(url) }
        let counter = RepeatCounter()
        let memURL = url.deletingLastPathComponent().appending(path: "answers.json")
        runner.counter = counter
        runner.history = HostFlowHistory(counter: counter, memory: AnswerMemory(url: memURL))
        let event = FlowEvent(scope: .approval, source: "terminal", app: "T")
        #expect(runner.decide(event, itemID: "a") == nil) // first time: no earlier event
        #expect(runner.decide(event, itemID: "b")?.outcome.actions.map(\.kind) == ["action.autoDeny"])
    }
}
