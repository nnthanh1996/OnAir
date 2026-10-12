import Foundation
import Testing
@testable import OnAirFlow

struct FlowLinksTests {
    @Test func aPlainLinkIsAPlaceToPlaceEdge() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links == [Link(from: t, port: "next", to: s, rule: nil)])
        #expect(p.cards.map(\.id) == [t, s])
        #expect(p.wires.isEmpty)
    }

    @Test func aRuleBetweenTwoPlacesCollapsesIntoItsLink() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: c); b.link(c, "yes", to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.count == 1)
        #expect(p.links[0].rule?.id == c)
        #expect(p.links[0].to == s)
        #expect(p.cards.map(\.id) == [t, s])
        #expect(p.wires.isEmpty)
    }

    @Test func anActionBetweenTwoPlacesCollapsesToo() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.pin")
        let s = b.add(KindID.state, ["name": .string("Pinned")])
        b.link(t, to: a); b.link(a, "next", to: s)
        #expect(FlowLinks.project(b.flow(scope: .feed)).links.first?.rule?.id == a)
    }

    @Test func aBranchingFlowStaysAsCards() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow"), k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.isEmpty)
        #expect(p.cards.count == 4)
        #expect(p.wires.count == 3)
    }

    @Test func aChainOfRulesStaysAsCards() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("terminal")])
        let s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.isEmpty)
        #expect(p.cards.count == 4)
    }

    @Test func linkIDsAreStableAndFanOutKeepsEdgeOrder() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("A")]), s2 = b.add(KindID.state, ["name": .string("B")])
        b.link(t, to: s2); b.link(t, to: s1)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.map(\.to) == [s2, s1])
        #expect(p.links[0].id == "\(t.uuidString)>\(s2.uuidString)")
    }
}
