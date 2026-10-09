import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowRunnerTests {
    func runner(_ flows: [Flow], confirm: Bool = true) throws -> FlowRunner {
        let store = FlowStore(url: flowTestURL())
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: confirm) }
        return FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("flow-state.json")))
    }
    let lowApproval = FlowEvent(scope: .approval, source: "claudeCode", risk: "low")

    @Test func firstMatchingFlowWinsInPriorityOrder() throws {
        let allow = FlowBuilder.quietApprovals(name: "Allow", priority: 2)
        var deny = FlowBuilder()
        let t = deny.add("trigger.approval"), d = deny.add("action.autoDeny")
        deny.link(t, to: d)
        let denyFlow = deny.flow(scope: .approval, name: "Deny", priority: 1)
        let r = try runner([allow, denyFlow])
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
        let r = try runner([first, second])
        let d = r.decide(FlowEvent(scope: .approval, source: "claudeCode", risk: "medium"), itemID: "i")
        #expect(d?.flow.name == "Second")
        #expect(d?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func noEnabledFlowsMeansNoDecision() throws {
        let r = try runner([])
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func draftsNeverRun() throws {
        let store = FlowStore(url: flowTestURL())
        try store.save(FlowBuilder.quietApprovals())
        let r = FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func anInvalidEnabledFlowIsSkipped() throws {
        // A flow enabled by an older build can contain a kind this build no longer has.
        let url = flowTestURL()
        let store = FlowStore(url: url)
        try store.save(FlowBuilder.quietApprovals())
        try store.enable(store.flows[0].id, confirmingRisk: true)
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "action.autoAllow", with: "action.teleport")
        try Data(text.utf8).write(to: url)
        let r = FlowRunner(store: FlowStore(url: url), states: FlowStateStore(url: flowTestURL("s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func enteringAStateIsRecordedForTheItem() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Asked")])
        b.link(t, to: s)
        let flow = b.flow(scope: .approval)
        let r = try runner([flow], confirm: false)
        let d = r.decide(lowApproval, itemID: "item-1")
        #expect(d?.outcome.newState == s)
        #expect(r.states.entry(for: "item-1")?.node == s)
    }
}
