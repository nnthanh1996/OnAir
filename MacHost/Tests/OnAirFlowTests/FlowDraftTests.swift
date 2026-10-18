import Foundation
import Testing
@testable import OnAirFlow

struct FlowDraftTests {
    func blankApproval() -> FlowDraft { FlowDraft.blank(scope: .approval, name: "Quiet") }

    // MARK: creation

    @Test func blankFlowStartsWithItsScopesTrigger() {
        let approval = blankApproval()
        #expect(approval.flow.status == .draft)
        #expect(approval.flow.nodes.map(\.kind) == ["trigger.approval"])
        #expect(approval.flow.nodes.first.map { CanvasPoint(x: $0.x, y: $0.y) } == CanvasPoint(x: 40, y: 40))
        #expect(FlowDraft.blank(scope: .feed, name: "x").flow.nodes.map(\.kind) == ["trigger.notification"])
    }

    @Test func aBlankFlowHasNothingToCompleteButStillValidates() {
        #expect(blankApproval().report.isValid)
    }

    // MARK: adding

    @Test func addNodeSnapsAndSeedsRequiredDefaults() throws {
        var d = blankApproval()
        let idOpt = d.addNode("cond.risk", at: CanvasPoint(x: 289, y: 51))
        let id = try #require(idOpt)
        let node = try #require(d.flow.node(id))
        #expect((node.x, node.y) == (280, 60))
        #expect(node.params == ["atMost": .choice("low")])
    }

    @Test func requiredTextSettingsStartEmptyAndAreReported() throws {
        var d = blankApproval()
        let idOpt = d.addNode("cond.app", at: CanvasPoint(x: 240, y: 40))
        let id = try #require(idOpt)
        #expect(d.flow.node(id)?.params.isEmpty == true)
        d.connect(from: d.flow.nodes[0].id, port: "next", to: id)
        #expect(d.issues(for: id) == [.missingParam(node: id, name: "app")])
    }

    @Test func optionalSettingsAreNotSeeded() throws {
        var d = blankApproval()
        let idOpt = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))
        let id = try #require(idOpt)
        #expect(d.flow.node(id)?.params["after"] == nil)
    }

    @Test func addNodeRefusesUnknownKindsWrongScopeAndASecondTrigger() {
        var d = blankApproval()
        let r1 = d.addNode("cond.nope", at: CanvasPoint(x: 0, y: 0))
        #expect(r1 == nil)
        let r2 = d.addNode("action.mute", at: CanvasPoint(x: 0, y: 0))
        #expect(r2 == nil) // feed only
        let r3 = d.addNode("trigger.approval", at: CanvasPoint(x: 0, y: 0))
        #expect(r3 == nil)
        #expect(d.flow.nodes.count == 1)
    }

    // MARK: moving and removing

    @Test func moveNodeSnaps() throws {
        var d = blankApproval()
        let idOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40))
        let id = try #require(idOpt)
        d.moveNode(id, to: CanvasPoint(x: 331, y: 111))
        #expect((d.flow.node(id)?.x, d.flow.node(id)?.y) == (340, 120))
    }

    @Test func moveNodeKeepsBlocksOnTheCanvas() throws {
        var d = blankApproval()
        let idOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40))
        let id = try #require(idOpt)
        d.moveNode(id, to: CanvasPoint(x: -75, y: -300))
        #expect((d.flow.node(id)?.x, d.flow.node(id)?.y) == (0, 0))
    }

    @Test func theTriggerCannotBeRemoved() {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let r4 = d.removeNode(trigger)
        #expect(!r4)
        #expect(d.flow.nodes.count == 1)
    }

    @Test func removingABlockRemovesItsWires() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        let allowOpt = d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 40))
        let allow = try #require(allowOpt)
        d.connect(from: trigger, port: "next", to: risk)
        d.connect(from: risk, port: "yes", to: allow)
        let r5 = d.removeNode(risk)
        #expect(r5)
        #expect(d.flow.edges.isEmpty)
        #expect(d.flow.nodes.map(\.id) == [trigger, allow])
        let r6 = d.removeNode(UUID())
        #expect(!r6) // unknown id
    }

    // MARK: wiring

    @Test func connectAddsAnEdge() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let askOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40))
        let ask = try #require(askOpt)
        let r7 = d.connect(from: trigger, port: "next", to: ask)
        #expect(r7)
        #expect(d.flow.edges == [Edge(from: trigger, port: "next", to: ask)])
    }

    @Test func connectingAnAlreadyWiredPortReplacesTheEdge() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let askOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40))
        let ask = try #require(askOpt)
        let allowOpt = d.addNode("action.autoAllow", at: CanvasPoint(x: 240, y: 120))
        let allow = try #require(allowOpt)
        d.connect(from: trigger, port: "next", to: ask)
        let r8 = d.connect(from: trigger, port: "next", to: allow)
        #expect(r8)
        #expect(d.flow.edges == [Edge(from: trigger, port: "next", to: allow)])
        #expect(d.report.issues.allSatisfy { if case .duplicatePort = $0 { false } else { true } })
    }

    @Test func connectRejectsSelfUnknownPortsAndInvalidTargets() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        let anyOpt = d.addNode(KindID.any, at: CanvasPoint(x: 240, y: 120))
        let any = try #require(anyOpt)
        let askOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 40))
        let ask = try #require(askOpt)
        d.connect(from: risk, port: "yes", to: ask)
        let before = d.flow.edges

        let r9 = d.connect(from: risk, port: "yes", to: risk)
        #expect(!r9) // itself
        let r10 = d.connect(from: risk, port: "maybe", to: ask)
        #expect(!r10) // no such port
        let r11 = d.connect(from: ask, port: "next", to: trigger)
        #expect(!r11) // into a trigger
        let r12 = d.connect(from: risk, port: "yes", to: any)
        #expect(!r12) // into "any state"
        let r13 = d.connect(from: risk, port: "yes", to: UUID())
        #expect(!r13) // unknown target
        let r14 = d.connect(from: UUID(), port: "next", to: ask)
        #expect(!r14) // unknown source
        #expect(d.flow.edges == before) // the rejected tries did not disturb the old wire
    }

    @Test func disconnectRemovesOnlyThatPort() throws {
        var d = blankApproval()
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        let allowOpt = d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 20))
        let allow = try #require(allowOpt)
        let askOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 100))
        let ask = try #require(askOpt)
        d.connect(from: risk, port: "yes", to: allow)
        d.connect(from: risk, port: "no", to: ask)
        d.disconnect(from: risk, port: "yes")
        #expect(d.flow.edges == [Edge(from: risk, port: "no", to: ask)])
    }

    @Test func disconnectCanTargetOneEdgeOfAFanOut() throws {
        var d = FlowDraft.blank(scope: .approval, name: "Fan")
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        let aOpt = d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 20))
        let a = try #require(aOpt)
        let bOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 100))
        let b = try #require(bOpt)
        d.flow.edges += [Edge(from: risk, port: "yes", to: a), Edge(from: risk, port: "yes", to: b)]
        d.disconnect(from: risk, port: "yes", to: a)
        #expect(d.flow.edges == [Edge(from: risk, port: "yes", to: b)])
    }

    // MARK: settings, name, validation

    @Test func setParamSetsAndClears() throws {
        var d = blankApproval()
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        d.setParam(risk, "atMost", .choice("medium"))
        #expect(d.flow.node(risk)?.params["atMost"] == .choice("medium"))
        d.setParam(risk, "atMost", nil)
        #expect(d.flow.node(risk)?.params["atMost"] == nil)
        d.setParam(UUID(), "atMost", .choice("low")) // unknown node: ignored
    }

    @Test func renameChangesTheName() {
        var d = blankApproval()
        d.rename("Quiet mornings")
        #expect(d.flow.name == "Quiet mornings")
    }

    @Test func issuesAreFoundPerBlockAndEqualityIgnoresTheCatalog() throws {
        var d = blankApproval()
        let appOpt = d.addNode("cond.app", at: CanvasPoint(x: 240, y: 40))
        let app = try #require(appOpt)
        #expect(d.issues(for: app).contains(.unreachable(node: app)))
        #expect(d.issues(for: d.flow.nodes[0].id).isEmpty)
        #expect(d == FlowDraft(flow: d.flow, catalog: Catalog([])))
    }

    @Test func aCompleteFlowValidates() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let riskOpt = d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40))
        let risk = try #require(riskOpt)
        let allowOpt = d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 20))
        let allow = try #require(allowOpt)
        let askOpt = d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 100))
        let ask = try #require(askOpt)
        d.connect(from: trigger, port: "next", to: risk)
        d.connect(from: risk, port: "yes", to: allow)
        d.connect(from: risk, port: "no", to: ask)
        #expect(d.report.isValid)
        #expect(d.report.riskyNodes == [allow])
    }
}
