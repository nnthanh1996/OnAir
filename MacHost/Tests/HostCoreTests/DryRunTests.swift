import Foundation
import OnAirFlow
import Testing
@testable import HostCore

struct DryRunTests {
    func mail(_ title: String = "Hi", urgency: String = "normal") -> DryRunSample {
        DryRunSample(id: title, label: "Mail · \(title)",
                     event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", urgency: urgency, text: title))
    }

    func muteMail() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app", ["app": .string("Mail")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        return b.flow(scope: .feed, name: "Mute mail")
    }

    @Test func rowsShowWhatTheFlowWouldDoAndWhichBlocksItVisited() {
        let flow = muteMail()
        let other = DryRunSample(id: "x", label: "Slack · Hey",
                                 event: FlowEvent(scope: .feed, source: "macApp", app: "Slack", text: "Hey"))
        let result = DryRun.run(flow, samples: [mail(), other])

        #expect(result.problem == nil)
        #expect(result.matchedCount == 1)
        let hit = result.rows[0], miss = result.rows[1]
        #expect(hit.matched)
        #expect(hit.actions == ["Mute"])
        #expect(hit.visited == Set(flow.nodes.map(\.id)))
        #expect(!miss.matched)
        #expect(miss.actions.isEmpty)
        #expect(miss.visited == Set(flow.nodes.prefix(2).map(\.id))) // trigger and the condition, not the action
    }

    @Test func aRunPerformsNothingAndKeepsNoState() {
        // Same flow, same sample, twice: identical, because dry run is a pure replay.
        let flow = muteMail()
        #expect(DryRun.run(flow, samples: [mail()]) == DryRun.run(flow, samples: [mail()]))
    }

    @Test func aFlowThatEndsInAStateReportsTheStateName() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let s = b.add(KindID.state, ["name": .string("Waiting")])
        b.link(t, to: s)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows[0].matched)
        #expect(result.rows[0].movesTo == "Waiting")
        #expect(result.rows[0].actions.isEmpty)
    }

    @Test func actionsReadWithTheirSettings() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.setUrgency", ["level": .choice("urgent")])
        b.link(t, to: a)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows[0].actions == ["Set urgency · Level: urgent"])
    }

    @Test func aFlowOfTheOtherScopeMatchesNothing() {
        let approvalSample = DryRunSample(id: "a", label: "a", event: FlowEvent(scope: .approval, source: "macApp"))
        let result = DryRun.run(muteMail(), samples: [approvalSample])
        #expect(result.rows[0].matched == false)
        #expect(result.rows[0].trace.isEmpty)
    }

    @Test func anInvalidFlowDoesNotRunAndSaysWhy() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app") // "app" missing
        b.link(t, to: c)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows.isEmpty)
        #expect(result.matchedCount == 0)
        #expect(result.problem == "Fix the highlighted blocks first")
    }

    @Test func aFlowLevelIssueIsNamedInsteadOfPointingAtTheCanvas() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.time", ["from": .int(1), "to": .int(2)])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: c1)
        let flow = b.flow(scope: .approval)
        let issues = FlowValidator.validate(flow).issues
        #expect(issues == [.cycle])
        let result = DryRun.run(flow, samples: DryRunSample.approvalWhatIfs(app: nil, catalog: .v1))
        #expect(result.rows.isEmpty)
        #expect(result.problem == "The rule loops back on itself")
    }

    @Test func noSamplesIsAProblemNotAZeroResult() {
        let result = DryRun.run(muteMail(), samples: [])
        #expect(result.rows.isEmpty)
        #expect(result.problem == "Nothing to try yet: no recent notifications")
    }

    @Test func approvalWhatIfsCoverEveryRiskLevelAndCarryTheAppName() {
        let samples = DryRunSample.approvalWhatIfs(app: "Terminal", catalog: .v1)
        #expect(samples.map(\.event.risk) == ["low", "medium", "high"])
        #expect(samples.allSatisfy { $0.event.scope == .approval && $0.event.app == "Terminal" && $0.event.source == "macApp" })
        #expect(samples.map(\.label) == ["Low risk · Terminal", "Medium risk · Terminal", "High risk · Terminal"])
        #expect(DryRunSample.approvalWhatIfs(app: nil, catalog: .v1).map(\.label) == ["Low risk", "Medium risk", "High risk"])
    }

    @Test func approvalFlowRunsAgainstWhatIfs() {
        let flow = FlowBuilder.quietApprovals()
        let result = DryRun.run(flow, samples: DryRunSample.approvalWhatIfs(app: nil, catalog: .v1))
        #expect(result.rows.map(\.actions) == [["Auto-allow"], ["Ask on watch"], ["Ask on watch"]])
        #expect(result.matchedCount == 3)
    }

    @Test func aHoldStateShowsItsNote() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let s = b.add(KindID.state, ["name": .string("S"), "behavior": .choice("hold"), "after": .duration(900)])
        b.link(t, to: s)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows[0].note == "Held; digest in 15 min")
        #expect(result.rows[0].movesTo == "S")
    }

    // 9. Pretend date
    @Test func aPretendDateFlipsTheTimeWindowOutcomeWithoutTouchingTheFlow() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time", ["from": .int(9), "to": .int(18),
                                     "days": .list(["mon", "tue", "wed", "thu", "fri"])])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let flow = b.flow(scope: .feed, name: "Work hours")
        func date(day: Int, hour: Int) -> Date {   // 1970-01-05 is a Monday, in the Mac's own calendar
            Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 5 + day, hour: hour))!
        }
        let monday = DryRun.run(flow, samples: [mail()], pretendNow: date(day: 0, hour: 10))
        let sunday = DryRun.run(flow, samples: [mail()], pretendNow: date(day: 6, hour: 10))
        #expect(monday.rows[0].matched)
        #expect(monday.rows[0].actions == ["Mute"])
        #expect(!sunday.rows[0].matched)
        // Without a pretend date nothing changes: the same call twice gives the same result.
        #expect(DryRun.run(flow, samples: [mail()]) == DryRun.run(flow, samples: [mail()]))
    }

    private func lockedMutesMail() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        return b.flow(scope: .feed, name: "Locked mutes")
    }

    @Test func nothingPretendedTakesNoAndPretendingLockedFlipsIt() {
        let flow = lockedMutesMail()
        #expect(DryRun.run(flow, samples: [mail()]).rows[0].matched == false)
        #expect(DryRun.run(flow, samples: [mail()], pretendMac: .locked).rows[0].matched)
        #expect(DryRun.run(flow, samples: [mail()], pretendMac: .idle).rows[0].matched == false)
    }

    @Test func pretendIdleIsIdleAtEveryMinutesSetting() {
        for minutes in [1, 5, 120] {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add("cond.mac", ["state": .choice("idle"), "minutes": .int(minutes)])
            let m = b.add("action.mute")
            b.link(t, to: c); b.link(c, "yes", to: m)
            #expect(DryRun.run(b.flow(scope: .feed), samples: [mail()], pretendMac: .idle).rows[0].matched, "\(minutes)")
            #expect(!DryRun.run(b.flow(scope: .feed), samples: [mail()], pretendMac: .active).rows[0].matched, "\(minutes)")
        }
    }

    @Test func pretendWatchDrivesTheWatchCondition() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.watch", ["state": .choice("away")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let flow = b.flow(scope: .feed)
        #expect(!DryRun.run(flow, samples: [mail()]).rows[0].matched)               // unknown is not away
        #expect(DryRun.run(flow, samples: [mail()], pretendWatch: false).rows[0].matched)
        #expect(!DryRun.run(flow, samples: [mail()], pretendWatch: true).rows[0].matched)
    }
}
