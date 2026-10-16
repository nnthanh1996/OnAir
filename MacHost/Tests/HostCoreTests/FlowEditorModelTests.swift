import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowEditorModelTests {
    func make(_ flow: Flow? = nil, samples: [DryRunSample] = []) -> (FlowEditorModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        let model = FlowEditorModel(flow: flow ?? FlowDraft.blank(scope: .approval, name: "New rule").flow,
                                    store: store, feedSamples: { samples })
        return (model, store, url)
    }

    // MARK: editing

    @Test func addNodeSelectsItAndMarksTheEditorDirty() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(!m.isDirty)
        let id = try #require(m.addNode("cond.risk"))
        #expect(m.selection == id)
        #expect(m.isDirty)
        #expect(m.flow.nodes.count == 2)
    }

    @Test func newBlocksLandRightOfTheLastOne() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let a = try #require(m.addNode("cond.risk"))
        let b = try #require(m.addNode("action.askOnWatch"))
        let ax = try #require(m.flow.node(a)?.x), bx = try #require(m.flow.node(b)?.x)
        #expect(bx > ax + CanvasGeometry.nodeWidth)
    }

    @Test func removeSelectedRemovesTheBlockAndClearsSelection() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.risk"))
        let removed = m.removeSelected()
        #expect(removed)
        #expect(m.flow.node(id) == nil)
        #expect(m.selection == nil)
    }

    @Test func theStartingBlockCannotBeRemoved() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        m.selection = m.flow.nodes[0].id
        let removed = m.removeSelected()
        #expect(!removed)
        #expect(m.flow.nodes.count == 1)
        #expect(m.selection == m.flow.nodes[0].id)
    }

    @Test func movingABlockMarksDirtyButKeepsTheDryRun() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun != nil)
        m.moveNode(m.flow.nodes[1].id, to: CanvasPoint(x: 500, y: 300))
        #expect(m.isDirty)
        #expect(m.dryRun != nil) // position does not change what the rule does
    }

    @Test func changingWhatARuleDoesClearsTheDryRun() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        m.setParam(m.flow.nodes[1].id, "atMost", .choice("medium"))
        #expect(m.dryRun == nil)
        #expect(m.selectedSample == nil)
    }

    // MARK: wiring

    @Test func draggingFromACardPortToABlockMakesAWire() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let cond = try #require(m.addNode("cond.risk"))
        let ask = try #require(m.addNode("action.askOnWatch"))
        let target = try #require(m.flow.node(ask))

        m.beginConnection(from: cond, port: "yes", at: CanvasPoint(x: 216, y: 70))
        #expect(m.pending == FlowEditorModel.PendingConnection(from: cond, port: "yes", tip: CanvasPoint(x: 216, y: 70)))
        m.dragConnection(to: CanvasPoint(x: target.x + 10, y: target.y + 10))
        #expect(m.pending?.tip == CanvasPoint(x: target.x + 10, y: target.y + 10))
        let made = m.endConnection(at: CanvasPoint(x: target.x + 10, y: target.y + 10))
        #expect(made)
        #expect(m.pending == nil)
        #expect(m.flow.edges == [Edge(from: cond, port: "yes", to: ask)])
    }

    @Test func droppingAPlacesLinkOnACardCancelsAndKeepsEveryLink() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let t = m.flow.nodes[0].id
        let a = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        let b = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 300)))
        for end in [a, b] {
            m.beginConnection(from: t, port: "next", at: CanvasPoint(x: 220, y: 70))
            let e = try #require(m.flow.node(end))
            m.endConnection(at: CanvasPoint(x: e.x + 10, y: e.y + 10))
        }
        _ = m.setRule(m.links.links[0].id, kind: "cond.risk")
        let card = try #require(m.addNode("action.askOnWatch", at: CanvasPoint(x: 800, y: 100)))
        let before = m.flow
        m.beginConnection(from: t, port: "next", at: CanvasPoint(x: 220, y: 70))
        let target = try #require(m.flow.node(card))
        #expect(!m.endConnection(at: CanvasPoint(x: target.x + 10, y: target.y + 10)))
        #expect(m.pending == nil)
        #expect(m.flow == before)
    }

    @Test func droppingOnABlockThatCannotTakeItLeavesTheOldWireAlone() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        let ask = try #require(m.addNode("action.askOnWatch"))
        let target = try #require(m.flow.node(ask))
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 216, y: 70))
        m.endConnection(at: CanvasPoint(x: target.x + 1, y: target.y + 1))
        let wired = m.flow.edges

        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 216, y: 70))
        let dropped = m.endConnection(at: CanvasPoint(x: 60, y: 60)) // over the trigger: empty canvas would make a state
        #expect(!dropped)
        #expect(m.pending == nil)
        #expect(m.flow.edges == wired)
    }

    @Test func droppingOnTheStartBlockIsRefused() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let ask = try #require(m.addNode("action.askOnWatch"))
        m.beginConnection(from: ask, port: "next", at: CanvasPoint(x: 0, y: 0))
        let trigger = m.flow.nodes[0]
        let dropped = m.endConnection(at: CanvasPoint(x: trigger.x + 5, y: trigger.y + 5))
        #expect(!dropped)
        #expect(m.flow.edges.isEmpty)
    }

    @Test func endConnectionWithoutABeginDoesNothing() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let dropped = m.endConnection(at: CanvasPoint(x: 10, y: 10))
        #expect(!dropped)
        #expect(!m.isDirty)
    }

    @Test func disconnectRemovesTheWire() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let ask = try #require(m.addNode("action.askOnWatch"))
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 0, y: 0))
        m.endConnection(at: CanvasPoint(x: (m.flow.node(ask)?.x ?? 0) + 5, y: (m.flow.node(ask)?.y ?? 0) + 5))
        m.disconnect(from: trigger, port: "next")
        #expect(m.flow.edges.isEmpty)
    }

    // MARK: saving

    @Test func savingWritesADraftToTheStoreAndClearsDirty() throws {
        let (m, store, url) = make(); defer { removeFlowTestDir(url) }
        m.rename("Mine")
        let saved = m.save()
        #expect(saved)
        #expect(!m.isDirty)
        #expect(m.saveError == nil)
        #expect(store.flows.map(\.name) == ["Mine"])
        #expect(store.flows.first?.status == .draft)
        #expect(!m.returnedToDraft) // it was a draft already
    }

    @Test func aSavedDraftThatIsIncompleteIsStillSaved() throws {
        let (m, store, url) = make(); defer { removeFlowTestDir(url) }
        m.addNode("cond.app") // unconnected, "app" missing
        let saved = m.save()
        #expect(saved)
        #expect(store.flows.count == 1)
    }

    @Test func editingAnEnabledRuleWarnsThenReturnsItToDraftOnSave() throws {
        let (_, store, url) = make(); defer { removeFlowTestDir(url) }
        let flow = FlowBuilder.muteAll(name: "Mute")
        try store.save(flow); try store.enable(flow.id, confirmingRisk: false)
        let enabled = try #require(store.flows.first)
        let m = FlowEditorModel(flow: enabled, store: store, feedSamples: { [] })

        #expect(m.willDisableOnSave)
        m.rename("Mute everything")
        let saved = m.save()
        #expect(saved)
        #expect(m.returnedToDraft)
        #expect(!m.willDisableOnSave)
        #expect(store.flows.first?.status == .draft)
        #expect(store.enabled(.feed).isEmpty)
    }

    @Test func aFailedSaveKeepsTheEditsAndSaysSo() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        try FlowStore(url: url).save(FlowBuilder.muteAll())
        // An unreadable rules file blocks saving (see FlowStore.load), so the store refuses every write.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        let store = FlowStore(url: url)
        let m = FlowEditorModel(flow: FlowDraft.blank(scope: .feed, name: "x").flow, store: store, feedSamples: { [] })
        m.rename("y")

        let saved = m.save()
        #expect(!saved)
        #expect(m.saveError == "Couldn't save the rule")
        #expect(m.isDirty)
        #expect(m.flow.name == "y")
    }

    // MARK: dry run

    @Test func approvalDryRunUsesWhatIfsAndTheAppName() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun?.rows.map(\.label) == ["Low risk", "Medium risk", "High risk"])
        m.whatIfApp = "  Terminal "
        m.runDryRun()
        #expect(m.dryRun?.rows.first?.label == "Low risk · Terminal")
    }

    @Test func feedDryRunUsesTheFeedSamples() throws {
        let sample = DryRunSample(id: "m1", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(FlowBuilder.muteAll(), samples: [sample]); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun?.rows.map(\.label) == ["Mail · Hi"])
        #expect(m.dryRun?.matchedCount == 1)
    }

    @Test func dryRunSelectsTheFirstMatchAndHighlightsItsBlocks() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.selectedSample == "risk:low")
        #expect(m.highlight == Set(m.flow.nodes.prefix(3).map(\.id))) // trigger, condition, auto-allow
        m.selectedSample = "risk:high"
        #expect(m.highlight == Set([m.flow.nodes[0].id, m.flow.nodes[1].id, m.flow.nodes[3].id])) // ... ask on watch
    }

    @Test func dryRunOnABrokenRuleHighlightsNothing() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        _ = try #require(m.addNode("cond.app")) // unconnected and missing "app"
        m.runDryRun()
        #expect(m.dryRun?.problem == "Fix the highlighted blocks first")
        #expect(m.highlight.isEmpty)
    }

    @Test func issuesAreReportedPerBlock() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let app = try #require(m.addNode("cond.app"))
        #expect(m.issues(for: app).contains(.missingParam(node: app, name: "app")))
    }

    // MARK: links

    @Test func draggingFromAPlaceOntoAStateMakesASelectedLink() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let state = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 220, y: 70))
        #expect(m.endConnection(at: CanvasPoint(x: 450, y: 120)))
        #expect(m.links.links.count == 1)
        #expect(m.selectedLink == m.links.links[0].id) // the picker opens on it
        #expect(m.links.links[0].to == state)
        #expect(m.isDirty)
    }

    @Test func droppingOnEmptyCanvasCreatesANamedState() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 220, y: 70))
        #expect(m.endConnection(at: CanvasPoint(x: 600, y: 300)))
        #expect(m.flow.nodes.count == 2)
        let made = try #require(m.flow.nodes.last)
        #expect(made.kind == KindID.state)
        #expect(made.string("name") == "New state")
        #expect(m.draft.report.isValid)
    }

    @Test func droppingOnTheTriggerCreatesNothing() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        _ = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[1].id, port: "next", at: CanvasPoint(x: 600, y: 130))
        #expect(!m.endConnection(at: CanvasPoint(x: 60, y: 60))) // over the trigger
        #expect(m.flow.nodes.count == 2)
    }

    @Test func pickingARuleEditsTheSelectedLinkAndDeleteRemovesIt() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        _ = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[0].id, port: "next", at: CanvasPoint(x: 220, y: 70))
        m.endConnection(at: CanvasPoint(x: 450, y: 120))
        let id = try #require(m.selectedLink)
        let rule = try #require(m.setRule(id, kind: "cond.risk"))
        #expect(m.links.links[0].rule?.id == rule)
        #expect(m.removeSelected())
        #expect(m.links.links.isEmpty)
        #expect(m.selectedLink == nil)
    }

    @Test func selectingABlockDeselectsTheLink() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let s = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.selectedLink = "x"
        m.selection = s
        #expect(m.selectedLink == nil)
    }

    @Test func aDropOverAHiddenRuleNodeStillMakesANewState() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        _ = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[0].id, port: "next", at: CanvasPoint(x: 220, y: 70))
        m.endConnection(at: CanvasPoint(x: 450, y: 120))
        let linkID = try #require(m.selectedLink)
        let ruleID = try #require(m.setRule(linkID, kind: "cond.risk"))
        let rule = try #require(m.flow.node(ruleID))
        #expect(!m.links.cards.contains { $0.id == ruleID }) // collapsed into the link, not drawn
        m.beginConnection(from: m.flow.nodes[0].id, port: "next", at: CanvasPoint(x: 220, y: 70))
        #expect(m.endConnection(at: CanvasPoint(x: rule.x + 5, y: rule.y + 5)))
        #expect(m.flow.nodes.last?.string("name") == "New state")
    }

    @Test func cachedLinksAndReportFollowEveryEdit() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(m.links == m.draft.links && m.report == m.draft.report)
        let s = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[0].id, port: "next", at: CanvasPoint(x: 220, y: 70))
        m.endConnection(at: CanvasPoint(x: 450, y: 120))
        let linkID = try #require(m.selectedLink)
        m.setRule(linkID, kind: "cond.app")
        m.moveNode(s, to: CanvasPoint(x: 600, y: 300))
        #expect(m.links == m.draft.links && m.report == m.draft.report)
        #expect(!m.report.issues.isEmpty) // the app condition has no app yet
    }

    @Test func legacyPortWiresStillConnectCards() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        let cond = try #require(m.flow.nodes.first { $0.kind == "cond.risk" })
        #expect(m.links.cards.contains { $0.id == cond.id }) // branching shape stays a card
    }

    @Test func setBehaviorSeedsAndClearsParams() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.notification"), s = b.add(KindID.state, ["name": .string("S")])
        b.link(t, to: s)
        let (m, _, url) = make(b.flow(scope: .feed)); defer { removeFlowTestDir(url) }
        m.setBehavior(s, .hold)
        #expect(m.flow.node(s)?.choice("behavior") == "hold")
        #expect(m.flow.node(s)?.duration("after") == 900)
        m.setBehavior(s, .none)
        #expect(m.flow.node(s)?.choice("behavior") == nil)
        #expect(m.flow.node(s)?.duration("delay") == nil)
        #expect(m.flow.node(s)?.duration("after") == 900) // the timer is the link's, kept
    }

    @Test func setBehaviorSeedsAReminderAtOneMinute() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("S")])
        b.link(t, to: s)
        let (m, _, url) = make(b.flow(scope: .approval)); defer { removeFlowTestDir(url) }
        m.setBehavior(s, .remindLater)
        #expect(m.flow.node(s)?.duration("delay") == 60)
        m.setBehavior(s, .escalate)
        #expect(m.flow.node(s)?.duration("delay") == 60)
    }

    @Test func setBehaviorIgnoresOutOfScopeChoice() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("S")])
        b.link(t, to: s)
        let (m, _, url) = make(b.flow(scope: .approval)); defer { removeFlowTestDir(url) }
        m.setBehavior(s, .hold)
        #expect(m.flow.node(s)?.choice("behavior") == nil)
        #expect(m.flow.node(s)?.duration("after") == nil)
    }

    // 5. Editor day chips
    @Test func dayChipsToggleInOrderAndAnEmptySelectionOmitsTheParam() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.time"))
        m.toggleDay(id, "wed"); m.toggleDay(id, "mon")
        #expect(m.flow.node(id)?.list("days") == ["mon", "wed"])
        m.toggleDay(id, "wed")
        #expect(m.flow.node(id)?.list("days") == ["mon"])
        m.toggleDay(id, "mon")
        #expect(m.flow.node(id)?.params["days"] == nil)
        m.toggleDay(id, "monday")                     // unknown name: ignored
        #expect(m.flow.node(id)?.params["days"] == nil)
        #expect(!m.report.issues.contains(.badParam(node: id, name: "days")))
    }

    @Test func allDayRemovesHoursAndUntickingItSeedsWorkingHours() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.time"))
        #expect(m.flow.node(id)?.int("from") == nil)          // a new block is all day
        m.setAllDay(id, false)
        #expect(m.flow.node(id)?.int("from") == 9)
        #expect(m.flow.node(id)?.int("to") == 18)
        m.setParam(id, "from", .int(7))
        m.setAllDay(id, false)                                // already set: unchanged
        #expect(m.flow.node(id)?.int("from") == 7)
        m.setAllDay(id, true)
        #expect(m.flow.node(id)?.int("from") == nil)
        #expect(m.flow.node(id)?.int("to") == nil)
    }

    @Test func theDayControlsIgnoreOtherBlocks() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.risk"))
        m.toggleDay(id, "mon"); m.setAllDay(id, false)
        #expect(m.flow.node(id)?.params["days"] == nil)
        #expect(m.flow.node(id)?.params["from"] == nil)
    }

    @Test func pretendingATimeIsNotAnEditAndIsPassedToTheDryRun() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time", ["days": .list(["sat", "sun"])])
        let a = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: a)
        let sample = DryRunSample(id: "x", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(b.flow(scope: .feed, name: "Weekends"), samples: [sample]); defer { removeFlowTestDir(url) }
        #expect(m.hasTimeWindow)
        let saturday = Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 10, hour: 12))!
        let monday = Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 5, hour: 12))!
        m.pretendDate = saturday
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == true)
        m.pretendDate = monday
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)
        #expect(!m.isDirty)
        #expect(m.flow.node(c)?.params == ["days": .list(["sat", "sun"])])   // the rule itself is unchanged
    }

    @Test func pretendingMacAndWatchIsNotAnEditAndReRunsTheDryRun() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let w = b.add("cond.watch", ["state": .choice("away")])
        let a = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: w); b.link(w, "yes", to: a)
        let sample = DryRunSample(id: "x", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(b.flow(scope: .feed, name: "Away and locked"), samples: [sample]); defer { removeFlowTestDir(url) }
        #expect(m.hasMacCondition)
        #expect(m.hasWatchCondition)
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)      // nothing pretended: unknown takes No
        m.pretendMac = .locked; m.pretendWatch = false
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == true)
        m.pretendMac = nil
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)
        #expect(!m.isDirty)
        #expect(m.flow.node(c)?.params == ["state": .choice("locked")])   // the rule itself is unchanged
    }

    @Test func flowsWithoutThePresenceConditionsHideTheirPretendRows() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(!m.hasMacCondition)
        #expect(!m.hasWatchCondition)
    }
}
