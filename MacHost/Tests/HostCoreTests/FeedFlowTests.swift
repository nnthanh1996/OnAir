import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct FeedFlowTests {
    /// The engine plus its scratch file; flows, flow state and learner all live in that folder,
    /// so one `removeFlowTestDir(url)` cleans everything.
    func engine(flows: [Flow]) throws -> (FeedEngine, URL) {
        let url = flowTestURL()
        let dir = url.deletingLastPathComponent()
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = false
        let l = Learner(file: dir.appending(path: "learner/feedback.json"))
        let reader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp"))
        let e = FeedEngine(settings: s, reader: reader, learner: l, model: nil, publish: { _ in },
                           pollInterval: .seconds(3600), now: { .now }, publishInterval: .seconds(3600),
                           appName: { _ in nil })
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        e.flowRunner = FlowRunner(store: store, states: FlowStateStore(url: dir.appending(path: "s.json")))
        return (e, url)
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
        let (e, eURL) = try engine(flows: [])
        defer { removeFlowTestDir(eURL) }
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteDropsTheItem() async throws {
        let (e, eURL) = try engine(flows: [flow("action.mute", whenApp: "Mail")])
        defer { removeFlowTestDir(eURL) }
        await e.ingest([mail("a")])
        #expect(e.items.isEmpty)
    }

    @Test func pinMakesItUrgentAndSetUrgencySetsTheBucket() async throws {
        let (pinned, pinnedURL) = try engine(flows: [flow("action.pin")])
        defer { removeFlowTestDir(pinnedURL) }
        await pinned.ingest([mail("a")])
        #expect(pinned.items.first?.bucket == .urgent)
        #expect(pinned.items.first?.why == "Pinned by rule")

        let (low, lowURL) = try engine(flows: [flow("action.setUrgency", ["level": .choice("low")])])
        defer { removeFlowTestDir(lowURL) }
        await low.ingest([mail("a", body: "urgent outage")])
        #expect(low.items.first?.bucket == .low)
    }

    @Test func aFlowThatDoesNotMatchLeavesNormalRanking() async throws {
        let (e, eURL) = try engine(flows: [flow("action.mute", whenApp: "Slack")])
        defer { removeFlowTestDir(eURL) }
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteNeverDropsAnApproval() async throws {
        let (e, eURL) = try engine(flows: [flow("action.mute")])
        defer { removeFlowTestDir(eURL) }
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

    private func stateFlow() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let s = b.add(KindID.state, ["name": .string("Seen")])
        b.link(t, to: s)
        return b.flow(scope: .feed)
    }

    @Test func mutingAnItemClearsItsFlowState() async throws {
        let (e, url) = try engine(flows: [flow("action.mute")])
        defer { removeFlowTestDir(url) }
        e.flowRunner?.states.set(flow: UUID(), node: UUID(), for: "a")
        await e.ingest([mail("a")])
        #expect(e.items.isEmpty)
        #expect(e.flowRunner?.states.entry(for: "a") == nil)
    }

    @Test func closingAPromptClearsItsFlowState() async throws {
        let (e, url) = try engine(flows: [])
        defer { removeFlowTestDir(url) }
        let hub = PromptHub()
        e.start(hub: hub, activity: AgentActivity())
        defer { e.stop() }
        let prompt = Prompt(source: "cli", title: "Deploy?", options: [Option(id: "y", label: "Yes")], expiresAt: .now + 3600)
        let id = FeedEngine.promptItemID(prompt.id)
        let waiter = Task { await hub.post(prompt) }
        for _ in 0..<200 where e.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(e.items.contains { $0.id == id })
        e.flowRunner?.states.set(flow: UUID(), node: UUID(), for: id)
        hub.cancel(prompt.id)
        _ = await waiter.value
        for _ in 0..<200 where !e.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(e.items.isEmpty)
        #expect(e.flowRunner?.states.entry(for: id) == nil)
    }

    @Test func itemsEvictedByTheMemoryCapLoseTheirFlowState() async throws {
        let (e, url) = try engine(flows: [stateFlow()])
        defer { removeFlowTestDir(url) }
        let base = Date.now
        let events = (0...FeedEngine.memoryLimit).map { i in
            ActivityEvent(id: "n\(i)", source: .macApp, kind: .notification, bundleID: "com.apple.mail", appName: "Mail",
                          sender: nil, title: "Hi", body: "", date: base.addingTimeInterval(Double(i)), grouped: 1)
        }
        await e.ingest(events)
        #expect(e.items.count == FeedEngine.memoryLimit)
        #expect(!e.items.contains { $0.id == "n0" })
        #expect(e.flowRunner?.states.entry(for: "n0") == nil)
        #expect(e.flowRunner?.states.entry(for: "n1") != nil)
    }

    @Test func recentSamplesAreTheCurrentItemsNewestFirstAndLimited() async throws {
        let (e, url) = try engine(flows: [])
        defer { removeFlowTestDir(url) }
        await e.ingest([mail("a"), mail("b"), mail("c")])

        let all = e.recentSamples()
        #expect(all.count == 3)
        #expect(all.allSatisfy { $0.event.scope == .feed && $0.event.app == "Mail" })
        #expect(all[0].label == "Mail · Hi")
        #expect(e.recentSamples(limit: 2).count == 2)
        #expect(Set(all.map(\.id)) == ["a", "b", "c"])
    }
}
