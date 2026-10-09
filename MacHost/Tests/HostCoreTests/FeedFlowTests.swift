import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct FeedFlowTests {
    func engine(flows: [Flow]) throws -> FeedEngine {
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = false
        let l = Learner(file: FileManager.default.temporaryDirectory.appending(path: "learner-\(UUID().uuidString)/feedback.json"))
        let reader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp"))
        let e = FeedEngine(settings: s, reader: reader, learner: l, model: nil, publish: { _ in },
                           pollInterval: .seconds(3600), now: { .now }, publishInterval: .seconds(3600),
                           appName: { _ in nil })
        let store = FlowStore(url: flowTestURL())
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        e.flowRunner = FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("s.json")))
        return e
    }

    func mail(_ id: String, kind: ActivityEvent.Kind = .notification, body: String = "") -> ActivityEvent {
        ActivityEvent(id: id, source: .macApp, kind: kind, bundleID: "com.apple.mail", appName: "Mail", sender: nil,
                      title: "Hi", body: body, date: .now, grouped: 1)
    }

    func flow(_ kind: String, _ params: [String: Param] = [:], whenApp app: String? = nil) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        if let app {
            let c = b.add("cond.app", ["app": .string(app)])
            b.link(t, to: c)
            let a = b.add(kind, params)
            b.link(c, "yes", to: a)
            return b.flow(scope: .feed)
        }
        let a = b.add(kind, params)
        b.link(t, to: a)
        return b.flow(scope: .feed)
    }

    @Test func noFlowsLeavesTheFeedUnchanged() async throws {
        let e = try engine(flows: [])
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteDropsTheItem() async throws {
        let e = try engine(flows: [flow("action.mute", whenApp: "Mail")])
        await e.ingest([mail("a")])
        #expect(e.items.isEmpty)
    }

    @Test func pinMakesItUrgentAndSetUrgencySetsTheBucket() async throws {
        let pinned = try engine(flows: [flow("action.pin")])
        await pinned.ingest([mail("a")])
        #expect(pinned.items.first?.bucket == .urgent)
        #expect(pinned.items.first?.why == "Pinned by rule")

        let low = try engine(flows: [flow("action.setUrgency", ["level": .choice("low")])])
        await low.ingest([mail("a", body: "urgent outage")])
        #expect(low.items.first?.bucket == .low)
    }

    @Test func aFlowThatDoesNotMatchLeavesNormalRanking() async throws {
        let e = try engine(flows: [flow("action.mute", whenApp: "Slack")])
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteNeverDropsAnApproval() async throws {
        let e = try engine(flows: [flow("action.mute")])
        await e.ingest([mail("approval:1", kind: .approval), mail("n:1")])
        #expect(e.items.map(\.id) == ["approval:1"])
    }

    @Test func stageMapsAnItemToAFlowEventWithoutLosingTheText() {
        let item = RankedItem(event: mail("a", body: "dinner"), score: 30, bucket: .normal, summary: "", ruleHit: false, why: nil)
        let e = FeedFlowStage.flowEvent(for: item)
        #expect(e.scope == .feed)
        #expect(e.source == "macApp")
        #expect(e.bundleID == "com.apple.mail")
        #expect(e.urgency == "normal")
        #expect(e.text.contains("dinner"))
    }
}
