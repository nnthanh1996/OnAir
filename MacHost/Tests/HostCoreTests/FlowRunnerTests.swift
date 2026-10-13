import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowRunnerTests {
    /// The runner plus its scratch file; the state file lives in the same folder, so one
    /// `removeFlowTestDir(url)` cleans both.
    func runner(_ flows: [Flow], confirm: Bool = true) throws -> (FlowRunner, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: confirm) }
        let states = FlowStateStore(url: url.deletingLastPathComponent().appending(path: "flow-state.json"))
        return (FlowRunner(store: store, states: states), url)
    }
    let lowApproval = FlowEvent(scope: .approval, source: "claudeCode", risk: "low")

    @Test func firstMatchingFlowWinsInPriorityOrder() throws {
        let allow = FlowBuilder.quietApprovals(name: "Allow", priority: 2)
        var deny = FlowBuilder()
        let t = deny.add("trigger.approval"), d = deny.add("action.autoDeny")
        deny.link(t, to: d)
        let denyFlow = deny.flow(scope: .approval, name: "Deny", priority: 1)
        let (r, url) = try runner([allow, denyFlow])
        defer { removeFlowTestDir(url) }
        #expect(r.decide(lowApproval, itemID: "i")?.flow.name == "Deny")
    }

    @Test func aFlowThatDoesNotMatchFallsThroughToTheNext() throws {
        var noMatch = FlowBuilder()
        let t = noMatch.add("trigger.approval")
        let c = noMatch.add("cond.risk", ["atMost": .choice("low")])
        let a = noMatch.add("action.autoDeny")
        noMatch.link(t, to: c); noMatch.link(c, "yes", to: a) // medium risk: no "no" edge
        let first = noMatch.flow(scope: .approval, name: "First", priority: 1)
        let second = FlowBuilder.quietApprovals(name: "Second", priority: 2)
        let (r, url) = try runner([first, second])
        defer { removeFlowTestDir(url) }
        let d = r.decide(FlowEvent(scope: .approval, source: "claudeCode", risk: "medium"), itemID: "i")
        #expect(d?.flow.name == "Second")
        #expect(d?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func noEnabledFlowsMeansNoDecision() throws {
        let (r, url) = try runner([])
        defer { removeFlowTestDir(url) }
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func draftsNeverRun() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        try store.save(FlowBuilder.quietApprovals())
        let r = FlowRunner(store: store, states: FlowStateStore(url: url.deletingLastPathComponent().appending(path: "s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func anInvalidEnabledFlowIsSkipped() throws {
        // A flow enabled by an older build can contain a kind this build no longer has.
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        try store.save(FlowBuilder.quietApprovals())
        try store.enable(store.flows[0].id, confirmingRisk: true)
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "action.autoAllow", with: "action.teleport")
        try Data(text.utf8).write(to: url)
        let r = FlowRunner(store: FlowStore(url: url), states: FlowStateStore(url: url.deletingLastPathComponent().appending(path: "s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func enteringAStateIsRecordedForTheItem() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Asked")])
        b.link(t, to: s)
        let flow = b.flow(scope: .approval)
        let (r, url) = try runner([flow], confirm: false)
        defer { removeFlowTestDir(url) }
        let d = r.decide(lowApproval, itemID: "item-1")
        #expect(d?.outcome.newState == s)
        #expect(r.states.entry(for: "item-1")?.node == s)
    }

    @Test func finishingAFlowClearsTheItemsState() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Asked")])
        let k = b.add("action.askOnWatch")
        b.link(t, to: s); b.link(s, to: k)
        let (r, url) = try runner([b.flow(scope: .approval)], confirm: false)
        defer { removeFlowTestDir(url) }
        #expect(r.decide(lowApproval, itemID: "item-1")?.outcome.newState == s)
        #expect(r.states.entry(for: "item-1") != nil)
        let second = r.decide(lowApproval, itemID: "item-1")
        #expect(second?.outcome.newState == nil)
        #expect(second?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        #expect(r.states.entry(for: "item-1") == nil)
    }
}
