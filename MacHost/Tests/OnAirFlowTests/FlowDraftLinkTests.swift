import Foundation
import Testing
@testable import OnAirFlow

struct FlowDraftLinkTests {
    /// Approval draft with a trigger and two named states A and B.
    func draft() -> (FlowDraft, t: UUID, a: UUID, b: UUID) {
        var d = FlowDraft.blank(scope: .approval, name: "Links")
        let t = d.flow.nodes[0].id
        let a = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))!
        let b = d.addNode(KindID.state, at: CanvasPoint(x: 460, y: 40))!
        d.setParam(a, "name", .string("A")); d.setParam(b, "name", .string("B"))
        return (d, t, a, b)
    }

    @Test func addLinkMakesAPlainEdgeAndRefusesBadEnds() {
        var (d, t, a, b) = draft()
        let r1 = d.addLink(from: t, to: a)
        #expect(r1)
        #expect(d.flow.edges == [Edge(from: t, port: "next", to: a)])
        let r2 = d.addLink(from: t, to: a)
        #expect(!r2)   // the pair already has a link
        let r3 = d.addLink(from: a, to: a)
        #expect(!r3)   // itself
        let r4 = d.addLink(from: a, to: t)
        #expect(!r4)   // a trigger takes no input
        let r5 = d.addLink(from: t, to: b)
        #expect(r5)    // fan-out is fine
        #expect(d.report.isValid)
    }

    @Test func setRuleInsertsAHiddenRuleNodeAndReplacesIt() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: t, to: b)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        let o6 = d.setRule(id, kind: "cond.risk")
        let first = try #require(o6)
        #expect(d.links.links.first?.rule?.id == first)
        #expect(d.flow.node(first)?.params == ["atMost": .choice("low")])
        let o7 = d.setRule(id, kind: "action.autoAllow")
        let second = try #require(o7)
        #expect(d.flow.node(first) == nil)           // the old rule is gone
        #expect(d.links.links.first?.rule?.id == second)
        #expect(d.links.cards.allSatisfy { $0.kind == KindID.state || $0.kind.hasPrefix("trigger") }) // rules have no card
        #expect(d.report.riskyNodes == [second])
        #expect(d.report.isValid)
    }

    @Test func setRuleRefusesOutOfScopeAndNonRuleKinds() {
        var (d, t, a, _) = draft()
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        let r8 = d.setRule(id, kind: "action.mute")
        #expect(r8 == nil)       // feed only
        let r9 = d.setRule(id, kind: KindID.state)
        #expect(r9 == nil)        // not a rule
        let r10 = d.setRule("nope", kind: "cond.risk")
        #expect(r10 == nil)
        #expect(d.flow.nodes.count == 3)
    }

    @Test func replacingARuleKeepsTheLinksPlaceInTheFanOutOrder() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: t, to: b)
        let idA = Link(from: t, port: "next", to: a, rule: nil).id
        d.setRule(idA, kind: "cond.risk")
        #expect(d.links.links.map(\.to) == [a, b]) // A still first
        d.setRule(idA, kind: "cond.time")
        #expect(d.links.links.map(\.to) == [a, b])
    }

    @Test func clearRuleAndRemoveLink() throws {
        var (d, t, a, _) = draft()
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        d.setRule(id, kind: "cond.risk")
        let r11 = d.clearRule(id)
        #expect(r11)
        #expect(d.flow.nodes.count == 3)
        #expect(d.flow.edges == [Edge(from: t, port: "next", to: a)])
        let r12 = d.removeLink(id)
        #expect(r12)
        #expect(d.flow.edges.isEmpty)
        let r13 = d.removeLink(id)
        #expect(!r13)
    }

    @Test func removingAPlaceRemovesItsLinksAndHiddenRules() {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        d.setRule(Link(from: t, port: "next", to: a, rule: nil).id, kind: "cond.risk")
        d.setRule(Link(from: a, port: "next", to: b, rule: nil).id, kind: "action.askOnWatch")
        let r14 = d.removeNode(a)
        #expect(r14)
        #expect(d.flow.nodes.map(\.id) == [t, b])   // no orphan rule nodes
        #expect(d.flow.edges.isEmpty)
        #expect(d.report.issues == [.unreachable(node: b)]) // only the now-unlinked state; no orphan rules
    }

    @Test func aTimerMovesTheLinkToTheTimeoutPortAndSetsAfter() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let id = Link(from: a, port: "next", to: b, rule: nil).id
        let r15 = d.setTimer(id, seconds: 120)
        #expect(r15)
        #expect(d.links.links.last?.port == "timeout")
        #expect(d.flow.node(a)?.params["after"] == .duration(120))
        #expect(d.report.isValid)
        let r16 = d.clearRule(id)
        #expect(r16)
        #expect(d.flow.node(a)?.params["after"] == nil)
        #expect(d.links.links.last?.port == "next")
    }

    @Test func aStateAllowsOneTimerAndOnlyStatesHaveTimers() {
        var (d, t, a, b) = draft()
        let c = d.addNode(KindID.state, at: CanvasPoint(x: 680, y: 40))!
        d.setParam(c, "name", .string("C"))
        d.addLink(from: t, to: a); d.addLink(from: a, to: b); d.addLink(from: a, to: c)
        let ab = Link(from: a, port: "next", to: b, rule: nil).id
        let ac = Link(from: a, port: "next", to: c, rule: nil).id
        let r17 = d.setTimer(ab, seconds: 60)
        #expect(r17)
        let r18 = d.setTimer(ac, seconds: 60)
        #expect(!r18)
        let r19 = d.setTimer(Link(from: t, port: "next", to: a, rule: nil).id, seconds: 60)
        #expect(!r19) // from the trigger
    }

    @Test func aTimerNeedsPositiveSecondsAndANamedState() {
        var (d, t, a, b) = draft()
        let any = d.addNode(KindID.any, at: CanvasPoint(x: 680, y: 40))!
        d.addLink(from: t, to: a); d.addLink(from: a, to: b); d.addLink(from: any, to: b)
        let ab = Link(from: a, port: "next", to: b, rule: nil).id
        let before = d.flow
        let zero = d.setTimer(ab, seconds: 0), negative = d.setTimer(ab, seconds: -5)
        let fromAny = d.setTimer(Link(from: any, port: "next", to: b, rule: nil).id, seconds: 60)
        #expect(!zero && !negative && !fromAny)
        #expect(d.flow == before)
    }

    @Test func clearingATimerLinkKeepsAfterWhileAnotherTimeoutEdgeLeaves() {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let card = d.addNode("action.askOnWatch", at: CanvasPoint(x: 680, y: 40))!
        let id = Link(from: a, port: "next", to: b, rule: nil).id
        d.setTimer(id, seconds: 60)
        d.flow.edges.append(Edge(from: a, port: "timeout", to: card)) // a wire from an AI flow
        d.clearRule(id)
        #expect(d.flow.node(a)?.params["after"] == .duration(60))
    }

    @Test func settingARuleOnATimerLinkLeavesTheTimeoutPort() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let id = Link(from: a, port: "next", to: b, rule: nil).id
        d.setTimer(id, seconds: 60)
        d.setRule(id, kind: "cond.risk")
        #expect(d.flow.node(a)?.params["after"] == nil)
        #expect(d.links.links.last?.port == "next")
    }

    @Test func aTimerIsRefusedWhenAnotherTimeoutEdgeLeavesTheState() {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let card = d.addNode("action.askOnWatch", at: CanvasPoint(x: 680, y: 40))!
        d.flow.edges.append(Edge(from: a, port: "timeout", to: card)) // a wire, not a link
        let before = d.flow
        let ok = d.setTimer(Link(from: a, port: "next", to: b, rule: nil).id, seconds: 60)
        #expect(!ok)
        #expect(d.flow == before)
    }
}
