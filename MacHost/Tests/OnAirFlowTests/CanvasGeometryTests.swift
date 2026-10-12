import Foundation
import Testing
@testable import OnAirFlow

struct CanvasGeometryTests {
    let catalog = Catalog.v1

    @Test func snapsToTheGrid() {
        #expect(CanvasGeometry.snapped(29) == 20)
        #expect(CanvasGeometry.snapped(31) == 40)
        #expect(CanvasGeometry.snapped(-9) == 0)
        #expect(CanvasGeometry.snapped(CanvasPoint(x: 51, y: 69)) == CanvasPoint(x: 60, y: 60))
    }

    @Test func inputAnchorIsTheLeftMiddle() {
        let node = Node(kind: "cond.app", x: 100, y: 200)
        #expect(CanvasGeometry.inputAnchor(of: node) == CanvasPoint(x: 100, y: 230))
    }

    @Test func outputPortsSpreadDownTheRightEdge() throws {
        let node = Node(kind: "cond.risk", x: 0, y: 0)
        let kind = try #require(catalog["cond.risk"])
        #expect(CanvasGeometry.outputAnchor(of: node, port: "yes", kind: kind) == CanvasPoint(x: 176, y: 20))
        #expect(CanvasGeometry.outputAnchor(of: node, port: "no", kind: kind) == CanvasPoint(x: 176, y: 40))
        #expect(CanvasGeometry.outputAnchor(of: node, port: "maybe", kind: kind) == nil)
    }

    @Test func aSinglePortSitsInTheMiddle() throws {
        let node = Node(kind: "action.pin", x: 20, y: 40)
        let kind = try #require(catalog["action.pin"])
        #expect(CanvasGeometry.outputAnchor(of: node, port: "next", kind: kind) == CanvasPoint(x: 196, y: 70))
    }

    @Test func triggersAndAnyStateTakeNoInput() throws {
        #expect(!CanvasGeometry.acceptsInput(try #require(catalog["trigger.notification"])))
        #expect(!CanvasGeometry.acceptsInput(try #require(catalog[KindID.any])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog[KindID.state])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog["cond.app"])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog["action.mute"])))
    }

    @Test func inputNodeFindsTheTopmostBlockUnderThePoint() {
        let trigger = Node(kind: "trigger.notification", x: 0, y: 0)
        let below = Node(kind: "action.mute", x: 200, y: 0)
        let above = Node(kind: "action.pin", x: 220, y: 10) // drawn later, so on top
        let flow = Flow(name: "t", scope: .feed, nodes: [trigger, below, above])
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 230, y: 30), in: flow, catalog: catalog, excluding: nil) == above.id)
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 205, y: 5), in: flow, catalog: catalog, excluding: nil) == below.id)
    }

    @Test func inputNodeSkipsTriggersTheExcludedNodeAndEmptyCanvas() {
        let trigger = Node(kind: "trigger.notification", x: 0, y: 0)
        let mute = Node(kind: "action.mute", x: 200, y: 0)
        let flow = Flow(name: "t", scope: .feed, nodes: [trigger, mute])
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 10, y: 10), in: flow, catalog: catalog, excluding: nil) == nil) // trigger
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 210, y: 10), in: flow, catalog: catalog, excluding: mute.id) == nil)
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 600, y: 600), in: flow, catalog: catalog, excluding: nil) == nil)
    }

    @Test func curveBendsByHalfTheDistanceButNeverLessThanForty() {
        let far = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 400, y: 100))
        #expect(far.control1 == CanvasPoint(x: 200, y: 0))
        #expect(far.control2 == CanvasPoint(x: 200, y: 100))
        let near = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 10, y: 0))
        #expect(near.control1 == CanvasPoint(x: 40, y: 0))
        #expect(near.control2 == CanvasPoint(x: -30, y: 0))
    }

    @Test func freeSpotStartsAtTheCornerThenGoesRightOfTheRightmostBlock() {
        #expect(CanvasGeometry.freeSpot(in: Flow(name: "t", scope: .feed)) == CanvasPoint(x: 40, y: 40))
        let nodes = [Node(kind: "trigger.notification", x: 40, y: 40), Node(kind: "action.mute", x: 300, y: 80)]
        #expect(CanvasGeometry.freeSpot(in: Flow(name: "t", scope: .feed, nodes: nodes)) == CanvasPoint(x: 536, y: 80))
    }

    @Test func linksLeaveTheMiddleOfTheRightEdge() {
        let n = Node(kind: KindID.state, x: 100, y: 40)
        #expect(CanvasGeometry.linkStart(of: n) == CanvasPoint(x: 100 + CanvasGeometry.nodeWidth, y: 40 + CanvasGeometry.nodeHeight / 2))
    }

    @Test func midpointIsTheCurvesCentre() {
        let c = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 200, y: 100))
        #expect(CanvasGeometry.midpoint(of: c) == CanvasPoint(x: 100, y: 50))
    }

    @Test func aSpotIsEmptyWhenNoBlockCoversIt() {
        let flow = Flow(name: "x", scope: .approval, nodes: [Node(kind: "trigger.approval", x: 40, y: 40)])
        #expect(!CanvasGeometry.isEmpty(at: CanvasPoint(x: 100, y: 60), in: flow))
        #expect(CanvasGeometry.isEmpty(at: CanvasPoint(x: 400, y: 400), in: flow))
    }
}
