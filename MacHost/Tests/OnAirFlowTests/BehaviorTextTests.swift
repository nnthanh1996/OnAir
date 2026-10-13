import Foundation
import Testing
@testable import OnAirFlow

struct BehaviorTextTests {
    private func state(_ params: [String: Param]) -> Node { Node(kind: KindID.state, params: params) }

    @Test func badgeAndSummary() {
        #expect(BehaviorText.badge(for: state([:])) == nil)
        let hold = state(["behavior": .choice("hold"), "after": .duration(900)])
        #expect(BehaviorText.badge(for: hold) == "HOLD")
        #expect(BehaviorText.summary(for: hold) == "Hold 15 min, then one summary")
        let esc = state(["behavior": .choice("escalate"), "delay": .duration(300)])
        #expect(BehaviorText.badge(for: esc) == "ESCALATE")
        #expect(BehaviorText.summary(for: esc) == "Escalate after 5 min")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("remindLater"), "delay": .duration(300)])) == "REMIND")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("remember"), "delay": .duration(600)])) == "REMEMBER")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("mute")])) == "MUTE")
    }

    @Test func dryRunNotes() {
        #expect(BehaviorText.note(for: state(["behavior": .choice("hold"), "after": .duration(900)])) == "Held; digest in 15 min")
        #expect(BehaviorText.note(for: state(["behavior": .choice("remindLater"), "delay": .duration(300)])) == "Would remind after 5 min")
        #expect(BehaviorText.note(for: state(["behavior": .choice("escalate"), "delay": .duration(300)])) == "Would escalate after 5 min")
        #expect(BehaviorText.note(for: state([:])) == nil)
    }

    @Test func menuShowsOnlyValidBehaviors() {
        #expect(BehaviorText.options(for: .feed) == [.none, .hold, .mute])
        #expect(BehaviorText.options(for: .approval) == [.none, .remember, .remindLater, .escalate])
    }

    @Test func chipCaptions() {
        func caption(_ kind: String, _ params: [String: Param]) -> String {
            var b = FlowBuilder()
            let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("S")])
            let l = b.add(kind, params)
            b.link(t, "next", to: l); b.link(l, "yes", to: s)
            let flow = b.flow(scope: .approval)
            let link = FlowLinks.project(flow, catalog: .v1).links[0]
            return LinkCaption.text(for: link, in: flow, catalog: .v1)
        }
        #expect(caption("cond.repeated", ["count": .int(3), "within": .duration(600), "by": .choice("app")]) == "IF Repeated · 3 in 10 min")
        #expect(caption("cond.command", ["words": .list(["rm"])]) == "IF Command contains 'rm'")
        #expect(caption("cond.answered", ["within": .duration(600), "answer": .choice("any")]) == "IF Answered before · 10 min")
    }
}
