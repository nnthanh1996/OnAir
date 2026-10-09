import Foundation
import Testing
@testable import OnAirFlow

struct FlowModelTests {
    @Test func flowRoundTripsThroughJSON() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        b.link(t, to: c)
        let flow = b.flow(scope: .approval, name: "Quiet")
        let data = try JSONEncoder().encode(flow)
        let back = try JSONDecoder().decode(Flow.self, from: data)
        #expect(back == flow)
    }

    @Test func everyParamTypeRoundTrips() throws {
        let params: [Param] = [.string("a"), .int(3), .bool(true), .choice("low"), .list(["x", "y"]), .duration(120)]
        for p in params {
            let back = try JSONDecoder().decode(Param.self, from: JSONEncoder().encode(p))
            #expect(back == p)
        }
    }

    @Test func unknownParamTypeFailsToDecodeInsteadOfCrashing() {
        let json = Data(#"{"type":"hologram","value":1}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Param.self, from: json) }
    }

    @Test func accessorsReturnOnlyTheMatchingType() {
        let n = Node(id: UUID(), kind: "k", params: ["a": .string("s"), "b": .int(2), "c": .choice("low"),
                                                      "d": .list(["z"]), "e": .duration(5)], x: 0, y: 0)
        #expect(n.string("a") == "s")
        #expect(n.int("b") == 2)
        #expect(n.choice("c") == "low")
        #expect(n.list("d") == ["z"])
        #expect(n.duration("e") == 5)
        #expect(n.string("b") == nil)
        #expect(n.int("missing") == nil)
    }

    @Test func lookupFindsNodesAndEdgesByPort() {
        var b = FlowBuilder()
        let a = b.add("cond.risk"), y = b.add("action.autoAllow"), n = b.add("action.askOnWatch")
        b.link(a, "yes", to: y)
        b.link(a, "no", to: n)
        let flow = b.flow(scope: .approval)
        #expect(flow.node(a)?.kind == "cond.risk")
        #expect(flow.edge(from: a, port: "yes")?.to == y)
        #expect(flow.edge(from: a, port: "no")?.to == n)
        #expect(flow.edge(from: a, port: "maybe") == nil)
    }
}
