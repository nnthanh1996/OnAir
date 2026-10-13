import Foundation
import Testing
@testable import OnAirFlow

struct FakeHistory: FlowHistory {
    var repeatCount = 0
    var remembered: String?
    func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int { repeatCount }
    func answer(for event: FlowEvent, within: TimeInterval) -> String? { remembered }
}

struct RoundOneTests {
    /// trigger → condition(yes) → action(askOnWatch), approval scope.
    private func approvalFlow(_ kind: String, _ params: [String: Param]) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add(kind, params)
        let a = b.add("action.askOnWatch")
        b.link(t, "next", to: c)
        b.link(c, "yes", to: a)
        return b.flow(scope: .approval)
    }

    private func feedFlow(_ kind: String, _ params: [String: Param]) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let a = b.add("action.pin")
        b.link(t, "next", to: c)
        b.link(c, "yes", to: a)
        return b.flow(scope: .feed)
    }

    private let repeated: [String: Param] = ["count": .int(3), "within": .duration(600), "by": .choice("app")]

    @Test func repeatedBoundary() {
        let flow = feedFlow("cond.repeated", repeated)
        let event = FlowEvent(scope: .feed, source: "macApp", app: "Mail")
        let engine = Engine()
        #expect(!engine.run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 1)).matched)
        #expect(engine.run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 2)).matched)
    }

    @Test func repeatedBySenderNeverMatchesApprovals() {
        var p = repeated; p["by"] = .choice("sender")
        let flow = approvalFlow("cond.repeated", p)
        let event = FlowEvent(scope: .approval, source: "macApp", app: "Mail")
        #expect(!Engine().run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 9)).matched)
        let withSender = FlowEvent(scope: .approval, source: "macApp", app: "Mail", sender: "a@b.c")
        #expect(!Engine().run(flow, event: withSender, state: nil, history: FakeHistory(repeatCount: 9)).matched)
    }

    @Test func commandMatchesCommandNotTitle() {
        let flow = approvalFlow("cond.command", ["words": .list(["rm"])])
        let hit = FlowEvent(scope: .approval, source: "terminal", text: "ok", command: "sudo RM -rf x")
        let titleOnly = FlowEvent(scope: .approval, source: "terminal", text: "rm everything", command: "ls")
        let none = FlowEvent(scope: .approval, source: "terminal", text: "rm", command: nil)
        #expect(Engine().run(flow, event: hit, state: nil).matched)
        #expect(!Engine().run(flow, event: titleOnly, state: nil).matched)
        #expect(!Engine().run(flow, event: none, state: nil).matched)
    }

    @Test func answeredBefore() {
        let event = FlowEvent(scope: .approval, source: "terminal", command: "ls")
        func run(_ answer: String, _ remembered: String?) -> Bool {
            let flow = approvalFlow("cond.answered", ["within": .duration(600), "answer": .choice(answer)])
            return Engine().run(flow, event: event, state: nil, history: FakeHistory(remembered: remembered)).matched
        }
        #expect(run("allow", "allow"))
        #expect(!run("allow", "deny"))
        #expect(run("deny", "deny"))
        #expect(run("any", "allow"))
        #expect(run("any", "deny"))
        #expect(!run("any", nil)) // expired or absent
    }

    @Test func emptyHistoryIsDefault() {
        let flow = feedFlow("cond.repeated", repeated)
        #expect(!Engine().run(flow, event: FlowEvent(scope: .feed, source: "macApp", app: "Mail"), state: nil).matched)
    }

    @Test func durationRangeRejectsBadValues() {
        let spec = Catalog.v1["cond.repeated"]!.params.first { $0.name == "within" }!
        for bad in [Double.nan, .infinity, 0, 30, 90_000] { #expect(!spec.accepts(.duration(bad))) }
        for good in [60.0, 600, 86_400] { #expect(spec.accepts(.duration(good))) }
    }

    @Test func validatorBehaviorRules() {
        func report(_ scope: Flow.Scope, _ params: [String: Param]) -> [FlowIssue] {
            var b = FlowBuilder()
            let t = b.add(scope == .feed ? "trigger.notification" : "trigger.approval")
            let s = b.add(KindID.state, (["name": .string("S")] as [String: Param]).merging(params) { $1 })
            b.link(t, "next", to: s)
            return FlowValidator.validate(b.flow(scope: scope)).issues
        }
        #expect(report(.feed, ["behavior": .choice("hold")]).contains { if case .missingParam(_, "after") = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("hold"), "after": .duration(900)]).isEmpty)
        // A hold's timer is 1 min…24 h; a legacy timer on a plain state keeps validating.
        #expect(!report(.feed, ["behavior": .choice("hold"), "after": .duration(5)]).isEmpty)
        #expect(report(.feed, ["after": .duration(30)]).isEmpty)
        #expect(report(.feed, ["behavior": .choice("mute"), "after": .duration(30)]).isEmpty)
        #expect(report(.approval, ["behavior": .choice("remember")]).contains { if case .missingParam(_, "delay") = $0 { true } else { false } })
        #expect(report(.approval, ["behavior": .choice("remember"), "delay": .duration(600)]).isEmpty)
        #expect(report(.approval, ["behavior": .choice("hold"), "after": .duration(900)]).contains { if case .wrongScope = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("escalate"), "delay": .duration(300)]).contains { if case .wrongScope = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("bogus")]).contains { if case .badParam = $0 { true } else { false } })
        #expect(report(.feed, [:]).isEmpty) // old flows stay valid
    }

    @Test func newKindsAreInTheCatalog() {
        #expect(Catalog.v1["cond.repeated"]?.scopes == [.feed, .approval])
        #expect(Catalog.v1["cond.command"]?.scopes == [.approval])
        #expect(Catalog.v1["cond.answered"]?.scopes == [.approval])
        #expect(Catalog.v1[KindID.state]?.params.map(\.name) == ["name", "after", "behavior", "delay", "escalateTo"])
    }
}
