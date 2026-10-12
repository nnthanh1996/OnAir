import Foundation
import Testing
@testable import OnAirFlow

struct ValidatorTests {
    /// trigger → risk low? yes → auto-allow, no → ask on watch.
    func quietApprovals() -> (Flow, [String: UUID]) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return (b.flow(scope: .approval), ["t": t, "c": c, "a": a, "k": k])
    }

    @Test func aGoodFlowIsValidAndListsItsRiskyNodes() {
        let (flow, ids) = quietApprovals()
        let report = FlowValidator.validate(flow)
        #expect(report.isValid)
        #expect(report.issues.isEmpty)
        #expect(report.riskyNodes == [ids["a"]!])
    }

    @Test func unknownKindIsInvalidNotACrash() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let h = b.add("hologram.beam")
        b.link(t, to: h)
        let report = FlowValidator.validate(b.flow(scope: .approval))
        #expect(report.issues.contains(.unknownKind(node: h, kind: "hologram.beam")))
        #expect(!report.isValid)
    }

    @Test func paramProblemsAreReportedPerNode() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("extreme"), "bogus": .bool(true)])
        let w = b.add("cond.time", ["from": .int(3)])
        b.link(t, to: c); b.link(c, "yes", to: w)
        let issues = FlowValidator.validate(b.flow(scope: .approval)).issues
        #expect(issues.contains(.badParam(node: c, name: "atMost")))
        #expect(issues.contains(.unknownParam(node: c, name: "bogus")))
        #expect(issues.contains(.missingParam(node: w, name: "to")))
    }

    @Test func nodeOutsideTheFlowsScopeIsRejected() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let m = b.add("action.mute") // feed only
        b.link(t, to: m)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.wrongScope(node: m)))
    }

    @Test func needsExactlyOneTrigger() {
        var none = FlowBuilder()
        none.add("action.askOnWatch")
        #expect(FlowValidator.validate(none.flow(scope: .approval)).issues.contains(.noTrigger))
        var two = FlowBuilder()
        two.add("trigger.approval"); two.add("trigger.approval")
        #expect(FlowValidator.validate(two.flow(scope: .approval)).issues.contains(.multipleTriggers))
    }

    @Test func severalLinksOnOnePortAreAllowedToDifferentTargets() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("A")])
        let s2 = b.add(KindID.state, ["name": .string("B")])
        b.link(t, to: s1); b.link(t, to: s2)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).isValid)
    }

    @Test func edgeProblems() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c)
        b.link(c, "yes", to: a)
        b.link(c, "yes", to: a)            // same port, same target twice
        b.link(c, "maybe", to: k)          // not a port of cond.risk
        let ghost = UUID()
        b.link(a, to: ghost)               // target does not exist
        let issues = FlowValidator.validate(b.flow(scope: .approval)).issues
        #expect(issues.contains(.duplicatePort(node: c, port: "yes")))
        #expect(issues.contains(.unknownPort(node: c, port: "maybe")))
        #expect(issues.contains(.danglingEdge(from: a, to: ghost)))
    }

    @Test func unreachableNodesAreReported() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let k = b.add("action.askOnWatch")
        let lonely = b.add("action.autoDeny")
        b.link(t, to: k)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.unreachable(node: lonely)))
    }

    @Test func aCycleWithoutAStateIsRejected() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.time", ["from": .int(1), "to": .int(2)])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: c1)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.cycle))
    }

    @Test func aLoopThroughAStateIsAllowed() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("Asked"), "after": .duration(120)])
        let s2 = b.add(KindID.state, ["name": .string("Escalated")])
        b.link(t, to: s1)
        b.link(s1, "timeout", to: s2)
        b.link(s2, "next", to: s1)
        let report = FlowValidator.validate(b.flow(scope: .approval))
        #expect(!report.issues.contains(.cycle))
        #expect(report.isValid)
    }

    @Test func anyIsARootAndNothingMayPointAtIt() {
        var ok = FlowBuilder()
        let t = ok.add("trigger.approval")
        let s = ok.add(KindID.state, ["name": .string("Asked")])
        let any = ok.add(KindID.any)
        let expired = ok.add(KindID.state, ["name": .string("Expired")])
        ok.link(t, to: s); ok.link(any, to: expired)
        #expect(FlowValidator.validate(ok.flow(scope: .approval)).isValid)

        var bad = ok
        bad.link(s, "next", to: any)
        #expect(FlowValidator.validate(bad.flow(scope: .approval)).issues.contains(.edgeIntoAny(node: any)))
    }
}
