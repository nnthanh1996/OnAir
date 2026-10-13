import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct ApprovalFlowTests {
    let allow = Option(id: "allow-once", label: "Allow once")
    let always = Option(id: "allow-always", label: "Always allow")
    let deny = Option(id: "deny", label: "Deny")

    /// The gate plus its scratch folder; callers must `defer { removeFlowTestDir(dir) }`.
    func gate(_ flows: [Flow]) throws -> (gate: ApprovalFlowGate, dir: URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        let states = FlowStateStore(url: url.deletingLastPathComponent().appending(path: "s.json"))
        return (ApprovalFlowGate(runner: FlowRunner(store: store, states: states)), url)
    }

    func prompt(risk: Risk, options: [Option]? = nil, source: String = "openclaw") -> Prompt {
        Prompt(source: source, title: "Run ls", options: options ?? [allow, always, deny], risk: risk,
               expiresAt: .now.addingTimeInterval(60))
    }

    func autoAllowFlow() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), a = b.add("action.autoAllow")
        b.link(t, to: a)
        return b.flow(scope: .approval)
    }

    @Test func lowRiskIsAutoAllowedWithTheOnceOption() throws {
        let (g, dir) = try gate([FlowBuilder.quietApprovals()])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .low)) == allow)
    }

    @Test func mediumRiskFollowsTheNoBranchAndAsks() throws {
        let (g, dir) = try gate([FlowBuilder.quietApprovals()])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .medium)) == nil)
    }

    @Test func highRiskIsNeverAutoAllowedEvenIfAFlowSaysSo() throws {
        let (g, dir) = try gate([autoAllowFlow()])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .high)) == nil)
        #expect(g.decide(prompt(risk: .low)) == allow)
    }

    @Test func aPromptWithoutAnAllowOptionAlwaysAsks() throws {
        // `onair ask` numbers its options "1", "2": no flow may guess which one means yes.
        let (g, dir) = try gate([FlowBuilder.quietApprovals(), autoAllowFlow()])
        defer { removeFlowTestDir(dir) }
        let cli = prompt(risk: .low, options: [Option(id: "1", label: "Deploy"), Option(id: "2", label: "Cancel")], source: "cli")
        #expect(g.decide(cli) == nil)
    }

    @Test func allowAlwaysIsNeverPicked() throws {
        let (g, dir) = try gate([autoAllowFlow()])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .low, options: [always, deny])) == nil)
    }

    @Test func theApproveOptionCountsForOtherSources() throws {
        let (g, dir) = try gate([FlowBuilder.quietApprovals()])
        defer { removeFlowTestDir(dir) }
        let approve = Option(id: "approve", label: "Approve")
        #expect(g.decide(prompt(risk: .low, options: [approve, Option(id: "deny", label: "Deny")])) == approve)
    }

    @Test func theVoiceDesksOwnCardsAreNeverIntercepted() throws {
        let (g, dir) = try gate([autoAllowFlow()])
        defer { removeFlowTestDir(dir) }
        let approve = Option(id: "approve", label: "Approve")
        let card = prompt(risk: .low, options: [approve, Option(id: "deny", label: "Deny")], source: "agent")
        #expect(g.decide(card) == nil)
    }

    @Test func anInterceptedPromptLeavesNoParkedState() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), a = b.add("action.autoAllow")
        let s = b.add(KindID.state, ["name": .string("Parked")])
        b.link(t, to: a); b.link(a, to: s)
        let (g, dir) = try gate([b.flow(scope: .approval)])
        defer { removeFlowTestDir(dir) }
        let p = prompt(risk: .low)
        #expect(g.decide(p) == allow)
        #expect(g.runner.states.entry(for: FeedEngine.promptItemID(p.id)) == nil)
    }

    @Test func autoDenyPicksDeny() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), d = b.add("action.autoDeny")
        b.link(t, to: d)
        let (g, dir) = try gate([b.flow(scope: .approval)])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .high)) == deny)
        #expect(g.decide(prompt(risk: .low, options: [Option(id: "1", label: "Deploy")])) == nil)
    }

    @Test func conditionsSeeTheSourceAndTheTitle() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add("cond.source", ["source": .choice("claudeCode")])
        let k = b.add("cond.keyword", ["words": .list(["rm -rf"])])
        let d = b.add("action.autoDeny")
        b.link(t, to: s); b.link(s, "yes", to: k); b.link(k, "yes", to: d)
        let (g, dir) = try gate([b.flow(scope: .approval)])
        defer { removeFlowTestDir(dir) }
        let risky = Prompt(source: "claude-code", title: "Bash: rm -rf /tmp/x", options: [allow, deny], risk: .medium,
                           expiresAt: .now.addingTimeInterval(60))
        #expect(g.decide(risky) == deny)
        let benign = Prompt(source: "claude-code", title: "Bash: ls", options: [allow, deny], risk: .medium,
                            expiresAt: .now.addingTimeInterval(60))
        #expect(g.decide(benign) == nil)
    }

    @Test func noFlowsMeansTheWatchIsAsked() throws {
        let (g, dir) = try gate([])
        defer { removeFlowTestDir(dir) }
        #expect(g.decide(prompt(risk: .low)) == nil)
    }

    @Test func hubAnswersAnInterceptedPromptWithoutEverPostingIt() async throws {
        let hub = PromptHub()
        let (g, dir) = try gate([FlowBuilder.quietApprovals()])
        defer { removeFlowTestDir(dir) }
        hub.interceptor = { g.decide($0) }
        let p = prompt(risk: .low)
        let outcome = await hub.post(p)
        #expect(outcome == .answered(allow))
        #expect(hub.pending.isEmpty)
    }

    @Test func hubPostsNormallyWhenTheInterceptorDeclinesOrReturnsAStrangeOption() async throws {
        let hub = PromptHub()
        hub.interceptor = { _ in Option(id: "not-an-option", label: "x") }
        let p = Prompt(source: "t", title: "t", options: [allow, deny], risk: .low, expiresAt: .now.addingTimeInterval(60))
        async let outcome = hub.post(p)
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.pending.map(\.id) == [p.id])
        hub.cancel(p.id)
        #expect(await outcome == .cancelled)
    }
}
