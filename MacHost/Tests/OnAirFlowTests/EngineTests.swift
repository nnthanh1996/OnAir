import Foundation
import Testing
@testable import OnAirFlow

struct EngineTests {
    let engine = Engine(calendar: {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }())

    func at(hour: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(hour * 3600)) // 1970-01-01 in UTC
    }

    /// risk at most low? yes → auto-allow, no → ask on watch.
    func quiet() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return b.flow(scope: .approval)
    }

    func approval(risk: String) -> FlowEvent { FlowEvent(scope: .approval, source: "claudeCode", risk: risk) }

    @Test func conditionPicksThePort() {
        let low = engine.run(quiet(), event: approval(risk: "low"), state: nil)
        #expect(low.actions.map(\.kind) == ["action.autoAllow"])
        #expect(low.matched)
        let high = engine.run(quiet(), event: approval(risk: "high"), state: nil)
        #expect(high.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func traceListsTheNodesAndPortsTaken() {
        let flow = quiet()
        let out = engine.run(flow, event: approval(risk: "low"), state: nil)
        #expect(out.trace.map(\.port) == ["next", "yes", "next"])
        #expect(out.trace.map(\.node) == [flow.nodes[0].id, flow.nodes[1].id, flow.nodes[2].id])
    }

    @Test func aFlowOnlySeesItsOwnScope() {
        let out = engine.run(quiet(), event: FlowEvent(scope: .feed, source: "macApp", risk: "low"), state: nil)
        #expect(!out.matched)
        #expect(out.trace.isEmpty)
    }

    @Test func aMissingEdgeEndsTheRunWithoutAMatch() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        b.link(t, to: c); b.link(c, "yes", to: a)  // no "no" edge
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(!out.matched)
    }

    @Test func actionsChainAndKeepTheirParams() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let u = b.add("action.setUrgency", ["level": .choice("high")])
        let p = b.add("action.pin")
        b.link(t, to: u); b.link(u, to: p)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp"), state: nil)
        #expect(out.actions == [ActionInvocation(kind: "action.setUrgency", params: ["level": .choice("high")]),
                                ActionInvocation(kind: "action.pin", params: [:])])
    }

    @Test func eachConditionKind() {
        func yes(_ kind: String, _ params: [String: Param], _ event: FlowEvent) -> Bool {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add(kind, params)
            let a = b.add("action.pin")
            b.link(t, to: c); b.link(c, "yes", to: a)
            return engine.run(b.flow(scope: .feed), event: event, state: nil).matched
        }
        let e = FlowEvent(scope: .feed, source: "claudeCode", app: "Mail", bundleID: "com.apple.mail",
                          sender: "Mom <mom@example.com>", urgency: "high", text: "Dinner is READY", date: at(hour: 12))
        #expect(yes("cond.app", ["app": .string("mail")], e))
        #expect(yes("cond.app", ["app": .string("com.apple.mail")], e))
        #expect(!yes("cond.app", ["app": .string("Slack")], e))
        #expect(yes("cond.source", ["source": .choice("claudeCode")], e))
        #expect(!yes("cond.source", ["source": .choice("terminal")], e))
        #expect(yes("cond.sender", ["sender": .string("mom")], e))
        #expect(!yes("cond.sender", ["sender": .string("dad")], e))
        #expect(yes("cond.urgency", ["atLeast": .choice("normal")], e))
        #expect(yes("cond.urgency", ["atLeast": .choice("high")], e))
        #expect(!yes("cond.urgency", ["atLeast": .choice("urgent")], e))
        #expect(yes("cond.keyword", ["words": .list(["ready", "late"])], e))
        #expect(!yes("cond.keyword", ["words": .list(["late"])], e))
        // A missing field never matches.
        let bare = FlowEvent(scope: .feed, source: "macApp")
        #expect(!yes("cond.sender", ["sender": .string("mom")], bare))
        #expect(!yes("cond.urgency", ["atLeast": .choice("low")], bare))
    }

    @Test func timeWindowCrossesMidnight() {
        func inWindow(from: Int, to: Int, hour: Int) -> Bool {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add("cond.time", ["from": .int(from), "to": .int(to)])
            let a = b.add("action.mute")
            b.link(t, to: c); b.link(c, "yes", to: a)
            return engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp", date: at(hour: hour)), state: nil).matched
        }
        #expect(inWindow(from: 22, to: 7, hour: 23))
        #expect(inWindow(from: 22, to: 7, hour: 3))
        #expect(!inWindow(from: 22, to: 7, hour: 12))
        #expect(!inWindow(from: 22, to: 7, hour: 7))   // the end hour is excluded
        #expect(inWindow(from: 9, to: 17, hour: 9))
        #expect(!inWindow(from: 9, to: 17, hour: 17))
        #expect(!inWindow(from: 5, to: 5, hour: 5))    // an empty window never matches
    }

    /// trigger → ask on watch → Asked; Asked --timeout(120s)--> Escalated; any → Expired.
    func staged() -> (Flow, asked: UUID, escalated: UUID, expired: UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let ask = b.add("action.askOnWatch")
        let asked = b.add(KindID.state, ["name": .string("Asked"), "after": .duration(120)])
        let notify = b.add("action.askOnWatch")
        let escalated = b.add(KindID.state, ["name": .string("Escalated")])
        let any = b.add(KindID.any)
        let cond = b.add("cond.risk", ["atMost": .choice("low")])
        let expired = b.add(KindID.state, ["name": .string("Expired")])
        b.link(t, to: ask); b.link(ask, to: asked)
        b.link(asked, "timeout", to: notify); b.link(notify, to: escalated)
        b.link(any, to: cond); b.link(cond, "yes", to: expired)
        return (b.flow(scope: .approval), asked, escalated, expired)
    }

    @Test func enteringAStateEndsTheRunAndRecordsIt() {
        let (flow, asked, _, _) = staged()
        let out = engine.run(flow, event: approval(risk: "high"), state: nil)
        #expect(out.newState == asked)
        #expect(out.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func advanceFollowsTimeoutOnlyOnceTheTimeHasPassed() {
        let (flow, asked, escalated, _) = staged()
        let early = engine.advance(flow, state: asked, elapsed: 119, event: approval(risk: "high"))
        #expect(!early.matched)
        let late = engine.advance(flow, state: asked, elapsed: 120, event: approval(risk: "high"))
        #expect(late.newState == escalated)
        #expect(late.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func advanceWithoutATimeoutDoesNothing() {
        let (flow, _, escalated, _) = staged()
        #expect(!engine.advance(flow, state: escalated, elapsed: 9999, event: approval(risk: "high")).matched)
    }

    @Test func anyTransitionAppliesFromEveryState() {
        let (flow, asked, _, expired) = staged()
        // "Asked" has no `next` edge, so the any-transition decides.
        let out = engine.run(flow, event: approval(risk: "low"), state: asked)
        #expect(out.newState == expired)
        #expect(!engine.run(flow, event: approval(risk: "high"), state: asked).matched)
    }

    @Test func aStateTheFlowNoLongerHasStartsOver() {
        let (flow, asked, _, _) = staged()
        let out = engine.run(flow, event: approval(risk: "high"), state: UUID())
        #expect(out.newState == asked)
    }

    @Test func aLoopTheValidatorWouldRejectStillStops() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c1 = b.add("cond.time", ["from": .int(0), "to": .int(23)])
        let c2 = b.add("cond.time", ["from": .int(0), "to": .int(23)])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: c1)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp", date: at(hour: 5)), state: nil)
        #expect(!out.matched)
        #expect(out.trace.count <= Engine.stepLimit + 1)
    }

    @Test func unknownKindsEndTheRunInsteadOfCrashing() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let h = b.add("hologram.beam")
        b.link(t, to: h)
        #expect(!engine.run(b.flow(scope: .approval), event: approval(risk: "low"), state: nil).matched)
    }

    @Test func anActionCycleFailsClosed() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a1 = b.add("action.pin")
        let a2 = b.add("action.pin")
        b.link(t, to: a1); b.link(a1, to: a2); b.link(a2, to: a1)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp"), state: nil)
        #expect(!out.matched)
        #expect(out.actions.isEmpty)
    }

    @Test func anUnknownKindAfterAnActionFailsClosed() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.pin")
        let h = b.add("hologram.beam")
        b.link(t, to: a); b.link(a, to: h)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp"), state: nil)
        #expect(!out.matched)
        #expect(out.actions.isEmpty)
    }

    @Test func anActionThenAMissingEdgeKeepsItsActions() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.pin")
        b.link(t, to: a)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp"), state: nil)
        #expect(out.actions.map(\.kind) == ["action.pin"])
    }

    @Test func emptySenderAndAppNeverMatch() {
        func yes(_ kind: String, _ params: [String: Param]) -> Bool {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add(kind, params)
            let a = b.add("action.pin")
            b.link(t, to: c); b.link(c, "yes", to: a)
            let e = FlowEvent(scope: .feed, source: "macApp", app: "Mail", bundleID: "com.apple.mail", sender: "Mom")
            return engine.run(b.flow(scope: .feed), event: e, state: nil).matched
        }
        #expect(!yes("cond.sender", ["sender": .string("")]))
        #expect(!yes("cond.app", ["app": .string("")]))
    }

    // MARK: fan-out

    func fanOut(guardedFirst: Bool) -> (Flow, low: UUID, other: UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let low = b.add(KindID.state, ["name": .string("Low")])
        let other = b.add(KindID.state, ["name": .string("Other")])
        if guardedFirst { b.link(t, to: c); b.link(t, to: other) } else { b.link(t, to: other); b.link(t, to: c) }
        b.link(c, "yes", to: low)
        return (b.flow(scope: .approval), low, other)
    }

    @Test func firstPassingLinkWins() {
        let (flow, low, other) = fanOut(guardedFirst: true)
        #expect(engine.run(flow, event: approval(risk: "low"), state: nil).newState == low)
        #expect(engine.run(flow, event: approval(risk: "high"), state: nil).newState == other)
    }

    @Test func linkOrderIsPriority() {
        let (flow, _, other) = fanOut(guardedFirst: false)
        #expect(engine.run(flow, event: approval(risk: "low"), state: nil).newState == other)
    }

    @Test func aFailingConditionWithoutANoWireFallsToTheNextLink() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("claudeCode")])
        let ask = b.add("action.askOnWatch")
        b.link(t, to: c1); b.link(t, to: c2); b.link(c1, "yes", to: ask); b.link(c2, "yes", to: ask)
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(out.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func whenEveryLinkFailsNothingMatches() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("terminal")])
        let ask = b.add("action.askOnWatch")
        b.link(t, to: c1); b.link(t, to: c2); b.link(c1, "yes", to: ask); b.link(c2, "yes", to: ask)
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(!out.matched)
        #expect(out.trace.last?.port == "no")
        #expect(out.trace.last?.node == c1) // the first failed condition is the one recorded
    }

    @Test func aFailingConditionWithANoWireDecidesBeforeLaterLinks() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let deny = b.add(KindID.state, ["name": .string("No")])
        let other = b.add(KindID.state, ["name": .string("Other")])
        b.link(t, to: c); b.link(t, to: other); b.link(c, "no", to: deny)
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(out.newState == deny)
    }
}
