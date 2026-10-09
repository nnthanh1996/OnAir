import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowListModelTests {
    func make() -> (FlowListModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        return (FlowListModel(store: store), store, url)
    }

    @Test func emptyStoreIsEmpty() {
        let (list, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(list.isEmpty)
        #expect(list.drafts.isEmpty)
        #expect(list.enabled(.feed).isEmpty)
    }

    @Test func rowsSplitIntoEnabledByScopeAndDrafts() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll(name: "Mute"), quiet = FlowBuilder.quietApprovals(name: "Quiet")
        let draft = FlowBuilder.muteAll(name: "Zzz draft")
        for f in [mute, quiet, draft] { try store.save(f) }
        try store.enable(mute.id, confirmingRisk: false)
        try store.enable(quiet.id, confirmingRisk: true)

        #expect(list.enabled(.feed).map(\.name) == ["Mute"])
        #expect(list.enabled(.approval).map(\.name) == ["Quiet"])
        #expect(list.drafts.map(\.name) == ["Zzz draft"])
        #expect(!list.isEmpty)
    }

    @Test func rowsSummarizeActionsAndFlagRiskAndProblems() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let quiet = FlowBuilder.quietApprovals(name: "Quiet")
        try store.save(quiet)
        var broken = FlowBuilder()
        let t = broken.add("trigger.notification")
        let c = broken.add("cond.app") // missing "app"
        broken.link(t, to: c)
        let bad = broken.flow(scope: .feed, name: "Broken")
        try store.save(bad)

        let rows = list.drafts
        let quietRow = try #require(rows.first { $0.name == "Quiet" })
        #expect(quietRow.summary == "Auto-allow, Ask on watch")
        #expect(quietRow.hasRiskyBlocks)
        #expect(quietRow.problems.isEmpty)
        let badRow = try #require(rows.first { $0.name == "Broken" })
        #expect(badRow.summary == "No actions yet")
        #expect(badRow.problems == ["“App” is required"])
        #expect(!badRow.hasRiskyBlocks)
    }

    @Test func enablingARiskyRuleNeedsConfirmationAndStaysADraftUntilThen() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let quiet = FlowBuilder.quietApprovals(name: "Quiet")
        try store.save(quiet)

        let first = list.enable(quiet.id, confirmingRisk: false)
        #expect(first == .needsConfirmation(FlowListModel.RiskSummary(
            flowName: "Quiet", lines: ["Auto-allow — acts without asking you"])))
        #expect(store.enabled(.approval).isEmpty)

        #expect(list.enable(quiet.id, confirmingRisk: true) == .enabled)
        #expect(store.enabled(.approval).count == 1)
    }

    @Test func enablingASafeRuleNeedsNoConfirmation() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll()
        try store.save(mute)
        #expect(list.enable(mute.id, confirmingRisk: false) == .enabled)
    }

    @Test func enablingAnInvalidRuleListsWhatIsWrong() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app")
        b.link(t, to: c)
        let bad = b.flow(scope: .feed)
        try store.save(bad)
        #expect(list.enable(bad.id, confirmingRisk: true) == .invalid(["“App” is required"]))
    }

    @Test func enablingAMissingRuleFailsPlainly() {
        let (list, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(list.enable(UUID(), confirmingRisk: false) == .failed("That rule no longer exists"))
    }

    @Test func disableAndDeleteReportNilOnSuccess() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll()
        try store.save(mute); try store.enable(mute.id, confirmingRisk: false)
        #expect(list.disable(mute.id) == nil)
        #expect(store.enabled(.feed).isEmpty)
        #expect(list.delete(mute.id) == nil)
        #expect(store.flows.isEmpty)
        #expect(list.disable(UUID()) == "That rule no longer exists")
    }

    @Test func makeNewIsNotSavedAndSortsLast() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 3)
        try store.save(a); try store.enable(a.id, confirmingRisk: false)

        let new = list.makeNew(scope: .feed)
        #expect(new.status == .draft)
        #expect(new.scope == .feed)
        #expect(new.priority == 4)
        #expect(new.nodes.map(\.kind) == ["trigger.notification"])
        #expect(store.flows.count == 1) // not saved
        #expect(list.makeNew(scope: .approval).priority == 0)
    }

    @Test func reorderingSwapsNeighboursInOneScopeOnly() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 0), b = FlowBuilder.muteAll(name: "B", priority: 1)
        let c = FlowBuilder.muteAll(name: "C", priority: 2)
        let approval = FlowBuilder.quietApprovals(name: "Q", priority: 7)
        for f in [a, b, c, approval] { try store.save(f) }
        for f in [a, b, c] { try store.enable(f.id, confirmingRisk: false) }
        try store.enable(approval.id, confirmingRisk: true)

        #expect(list.move(c.id, up: true) == nil)
        #expect(list.enabled(.feed).map(\.name) == ["A", "C", "B"])
        #expect(store.flows.first { $0.id == approval.id }?.priority == 7) // other scope untouched
    }

    @Test func reorderingAtTheEndsIsANoOp() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 0), b = FlowBuilder.muteAll(name: "B", priority: 1)
        for f in [a, b] { try store.save(f); try store.enable(f.id, confirmingRisk: false) }

        #expect(!list.canMove(a.id, up: true))
        #expect(!list.canMove(b.id, up: false))
        #expect(list.canMove(a.id, up: false))
        #expect(list.move(a.id, up: true) == nil)
        #expect(list.enabled(.feed).map(\.name) == ["A", "B"])
        #expect(!list.canMove(UUID(), up: true))
    }
}
