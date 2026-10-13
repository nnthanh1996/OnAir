import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct StateBehaviorTests {
    // --- digest ---
    @Test func digestCountsOnlyAndNamesApps() {
        let items = (0..<5).map { i in
            RankedItem.testItem(id: "n\(i)", app: i < 3 ? "Mail" : "Slack", title: "SECRET subject \(i)", body: "SECRET body")
        }
        let digest = FeedFlowStage.digest(of: items, date: Date(timeIntervalSince1970: 0))
        #expect(digest.event.title == "5 notifications")
        #expect(digest.event.body == "Mail 3, Slack 2")
        #expect(digest.summary == "Mail 3, Slack 2")
        #expect(!(digest.event.title + digest.event.body + digest.summary).contains("SECRET"))
        #expect(FeedFlowStage.digest(of: [items[0]], date: .now).event.title == "1 notification")
    }

    // --- held items ---
    @Test func heldItemsReleaseByGroupFlowAndAll() {
        let held = HeldItems()
        let f = UUID(), n = UUID(), g = UUID()
        held.hold(.testItem(id: "a", app: "Mail"), itemID: "a", flow: f, node: n)
        held.hold(.testItem(id: "b", app: "Mail"), itemID: "b", flow: f, node: n)
        held.hold(.testItem(id: "c", app: "Slack"), itemID: "c", flow: g, node: n)
        #expect(held.contains("a") && !held.contains("z"))
        #expect(held.group(of: "a") == HeldItems.Group(flow: f, node: n))
        #expect(held.release(group: .init(flow: f, node: n)).map(\.event.id).sorted() == ["a", "b"])
        #expect(held.group(of: "a") == nil)
        #expect(held.releaseAll(flow: g).map(\.event.id) == ["c"])
        #expect(held.releaseEverything().isEmpty)
    }

    // --- hub ---
    @Test func realertEmitsOnlyForPendingPrompts() async throws {
        let hub = PromptHub()
        let prompt = Prompt.testPrompt(expiresIn: 600)
        let seen = Box<[PromptHub.Event]>([])
        let stream = hub.events()
        let task = Task { for await e in stream { seen.value.append(e); if seen.value.count == 2 { break } } }
        let waiter = Task { await hub.post(prompt) }
        try await Task.sleep(for: .milliseconds(50))
        hub.realert(UUID()) // unknown: ignored
        hub.realert(prompt.id)
        await task.value
        #expect(seen.value == [.posted(prompt), .realert(prompt)])
        hub.cancel(prompt.id)
        #expect(await waiter.value == .cancelled)
        hub.realert(prompt.id) // closed: ignored (nothing left to observe it, but must not crash)
    }

    @Test func onUserAnswerFiresForUserNotInterceptor() async throws {
        let hub = PromptHub()
        let answered = Box<[String]>([])
        hub.onUserAnswer = { _, option in answered.value.append(option.id) }
        let prompt = Prompt.testPrompt(expiresIn: 600)
        let waiter = Task { await hub.post(prompt) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try hub.answer(promptId: prompt.id, optionId: prompt.options[0].id)
        _ = await waiter.value
        #expect(answered.value == [prompt.options[0].id])

        let auto = PromptHub()
        let autoAnswered = Box(0)
        auto.onUserAnswer = { _, _ in autoAnswered.value += 1 }
        auto.interceptor = { $0.options.first }
        _ = await auto.post(Prompt.testPrompt(expiresIn: 600))
        #expect(autoAnswered.value == 0) // auto-answers are never "the user's answer"
    }

    // --- approval gate ---
    @Test func commandIsBodyElseTitle() {
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run?", body: "rm -rf x")) == "rm -rf x")
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run ls", body: "  ")) == "Run ls")
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run ls", body: nil)) == "Run ls")
    }

    @Test func answerKindMapsOnlyStandardOptions() {
        #expect(ApprovalFlowGate.answerKind(of: Option(id: "allow-once", label: "")) == "allow")
        #expect(ApprovalFlowGate.answerKind(of: Option(id: "approve", label: "")) == "allow")
        #expect(ApprovalFlowGate.answerKind(of: Option(id: "deny", label: "")) == "deny")
        #expect(ApprovalFlowGate.answerKind(of: Option(id: "allow-always", label: "")) == nil)
        #expect(ApprovalFlowGate.answerKind(of: Option(id: "1", label: "")) == nil)
    }

    // --- remember / remind / escalate through StateBehaviors ---
    @Test func rememberRecordsOnlyUserWatchAnswers() throws {
        let fx = try Fixture(behavior: "remember", params: ["delay": .duration(600)], scope: .approval)
        defer { fx.cleanup() }
        let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(prompt) // enters the state
        fx.behaviors.userAnswered(prompt, option: Option(id: "allow-once", label: "Allow"))
        #expect(fx.memory.answer(app: prompt.app?.name, command: "ls", within: 600) == "allow")
    }

    @Test func rememberSkipsHighRiskAlwaysAndUnknownOptions() throws {
        let fx = try Fixture(behavior: "remember", params: ["delay": .duration(600)], scope: .approval)
        defer { fx.cleanup() }
        let high = Prompt.testPrompt(title: "Run", body: "rm x", risk: .high)
        _ = fx.gate.decide(high)
        fx.behaviors.userAnswered(high, option: Option(id: "allow-once", label: "Allow"))
        #expect(fx.memory.answer(app: high.app?.name, command: "rm x", within: 600) == nil)
        let odd = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(odd)
        fx.behaviors.userAnswered(odd, option: Option(id: "maybe", label: "Maybe"))
        #expect(fx.memory.answer(app: odd.app?.name, command: "ls", within: 600) == nil)
        let always = Prompt.testPrompt(title: "Run", body: "pwd", risk: .low)
        _ = fx.gate.decide(always)
        fx.behaviors.userAnswered(always, option: Option(id: "allow-always", label: "Always"))
        #expect(fx.memory.answer(app: always.app?.name, command: "pwd", within: 600) == nil)
    }

    @Test func rememberNeedsThePromptToRestInARememberState() throws {
        let fx = try Fixture(behavior: "remindLater", params: ["delay": .duration(600)], scope: .approval)
        defer { fx.cleanup() }
        let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(prompt)
        fx.behaviors.userAnswered(prompt, option: Option(id: "allow-once", label: "Allow"))
        #expect(fx.memory.answer(app: prompt.app?.name, command: "ls", within: 600) == nil)
    }

    /// The real path: hub → gate → remember state; the user's answer is kept, a later auto-answer
    /// (Answered before → Auto-allow) is not recorded and does not refresh the remembered one.
    @Test func autoAnswersAreNeverRemembered() async throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.answered", ["within": .duration(3600), "answer": .choice("allow")])
        let a = b.add("action.autoAllow")
        let s = b.add(KindID.state, ["name": .string("S"), "behavior": .choice("remember"), "delay": .duration(3600)])
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: s)
        let fx = try Fixture(flow: b.flow(scope: .approval))
        defer { fx.cleanup() }
        let hub = PromptHub()
        hub.interceptor = { [gate = fx.gate] in gate.decide($0) }
        hub.onUserAnswer = { [behaviors = fx.behaviors] in behaviors.userAnswered($0, option: $1) }

        let first = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        let waiter = Task { await hub.post(first) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.pending.map(\.id) == [first.id]) // asked on the watch
        _ = try hub.answer(promptId: first.id, optionId: "allow-once")
        _ = await waiter.value
        #expect(fx.memory.answer(app: nil, command: "ls", within: 100) == "allow")

        fx.clock.advance(500)
        let second = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        #expect(await hub.post(second) == .answered(Option(id: "allow-once", label: "Allow")))
        // Still only the user's answer from 500 s ago: the auto-answer recorded nothing.
        #expect(fx.memory.answer(app: nil, command: "ls", within: 100) == nil)
        #expect(fx.memory.answer(app: nil, command: "ls", within: 600) == "allow")
    }

    @Test func remindAndEscalateRealertWithFallbackForIphone() throws {
        for (behavior, to) in [("remindLater", nil), ("escalate", "watch"), ("escalate", "iphone")] as [(String, String?)] {
            var params: [String: Param] = ["delay": .duration(300)]
            if let to { params["escalateTo"] = .choice(to) }
            let fx = try Fixture(behavior: behavior, params: params, scope: .approval)
            defer { fx.cleanup() }
            let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
            fx.pendingIDs.insert(FeedEngine.promptItemID(prompt.id))
            _ = fx.gate.decide(prompt)
            fx.clock.advance(299); fx.timers.tick()
            #expect(fx.realerted.isEmpty)
            fx.clock.advance(2); fx.timers.tick()
            fx.clock.advance(600); fx.timers.tick()
            #expect(fx.realerted == [prompt.id], "\(behavior)/\(to ?? "-")")
        }
    }

    @Test func remindSkipsAnsweredPromptsAndDisabledFlows() throws {
        let fx = try Fixture(behavior: "remindLater", params: ["delay": .duration(300)], scope: .approval)
        defer { fx.cleanup() }
        let answered = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(answered) // not in pendingIDs: answered meanwhile
        fx.clock.advance(301); fx.timers.tick()
        #expect(fx.realerted.isEmpty)

        let fx2 = try Fixture(behavior: "remindLater", params: ["delay": .duration(300)], scope: .approval)
        defer { fx2.cleanup() }
        let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        fx2.pendingIDs.insert(FeedEngine.promptItemID(prompt.id))
        _ = fx2.gate.decide(prompt)
        try fx2.runner.store.disable(fx2.flow.id)
        fx2.clock.advance(301); fx2.timers.tick()
        #expect(fx2.realerted.isEmpty)
    }

    @Test func muteDropsFeedItem() async throws {
        let fx = try Fixture(behavior: "mute", params: [:], scope: .feed)
        defer { fx.cleanup() }
        let kept = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        #expect(kept.isEmpty)
        #expect(fx.runner.states.entry(for: "n1") == nil)
    }

    // --- hold ---
    @Test func holdKeepsItemOffFeedThenReleasesOneDigest() async throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        defer { fx.cleanup() }
        _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        _ = await fx.feed.testIngest(.testItem(id: "n2", app: "Slack"))
        _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail")) // delivered again: still held once
        #expect(fx.feed.testRankedIDs.isEmpty)
        fx.clock.advance(901); fx.timers.tick()
        #expect(fx.feed.testRankedIDs.count == 1) // ONE digest
        #expect(fx.feed.testRankedTitles == ["2 notifications"])
        #expect(fx.runner.states.entry(for: "n1") == nil && fx.runner.states.entry(for: "n2") == nil)
        #expect(!fx.feed.held.contains("n1"))
    }

    @Test func releasesOnFlowChange() async throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        defer { fx.cleanup() }
        _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        try fx.runner.store.disable(fx.flow.id)
        #expect(fx.feed.testRankedTitles == ["1 notification"])
        #expect(fx.runner.states.entry(for: "n1") == nil)
    }

    @Test func releasesOnFlowDeleteAndEdit() async throws {
        let mutations: [(Fixture) throws -> Void] = [
            { try $0.runner.store.delete($0.flow.id) },
            { try $0.runner.store.save($0.flow.renamed("Edited")) },
        ]
        for mutate in mutations {
            let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
            defer { fx.cleanup() }
            _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
            try mutate(fx)
            #expect(fx.feed.testRankedTitles == ["1 notification"])
        }
    }

    @Test func otherFlowsKeepTheirHeldItems() async throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        defer { fx.cleanup() }
        _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        try fx.runner.store.save(FlowBuilder.muteAll(name: "Other")) // a different flow changes
        #expect(fx.feed.testRankedIDs.isEmpty)
        #expect(fx.feed.held.contains("n1"))
    }

    @Test func releasesOnQuit() async throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        defer { fx.cleanup() }
        _ = await fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        fx.behaviors.quit()
        #expect(fx.feed.testRankedTitles == ["1 notification"])
        #expect(fx.published.value.contains { if case .feed(_, let items) = $0 { items.map(\.title) == ["1 notification"] } else { false } })
    }
}

// MARK: - Fixtures

/// One flow (trigger → state with `behavior`) wired the way the app wires it: store changes release
/// held items, timers drive the behaviors, the gate shares the runner.
@MainActor final class Fixture {
    let flow: Flow
    let clock = FlowClock()
    let url: URL
    let runner: FlowRunner
    let memory: AnswerMemory
    let feed: FeedEngine
    let timers: FlowTimers
    let behaviors: StateBehaviors
    let gate: ApprovalFlowGate
    let published = Box<[Message]>([])
    private let pending = Box<Set<String>>([])
    private let realerts = Box<[UUID]>([])
    var pendingIDs: Set<String> {
        get { pending.value }
        set { pending.value = newValue }
    }
    var realerted: [UUID] { realerts.value }

    convenience init(behavior: String, params: [String: Param], scope: Flow.Scope) throws {
        var b = FlowBuilder()
        let t = b.add(scope == .feed ? "trigger.notification" : "trigger.approval")
        let s = b.add(KindID.state, ["name": .string("S"), "behavior": .choice(behavior)].merging(params) { $1 })
        b.link(t, to: s)
        try self.init(flow: b.flow(scope: scope))
    }

    init(flow: Flow) throws {
        self.flow = flow
        url = flowTestURL()
        let dir = url.deletingLastPathComponent()
        let store = FlowStore(url: url)
        try store.save(flow); try store.enable(flow.id, confirmingRisk: true)
        let clock = clock
        runner = FlowRunner(store: store, states: FlowStateStore(url: dir.appending(path: "s.json"), now: { clock.now }))
        let counter = RepeatCounter(now: { clock.now })
        memory = AnswerMemory(url: dir.appending(path: "answers.json"), now: { clock.now })
        runner.counter = counter
        runner.history = HostFlowHistory(counter: counter, memory: memory)
        feed = FeedEngine.testEngine(dir: dir, now: { clock.now }, published: published)
        feed.flowRunner = runner
        timers = FlowTimers(runner: runner, now: { clock.now })
        gate = ApprovalFlowGate(runner: runner)
        behaviors = StateBehaviors(runner: runner, feed: feed, memory: memory,
                                   pending: { [pending] in pending.value.contains($0) },
                                   realert: { [realerts] in realerts.value.append($0) })
        behaviors.wire(timers: timers)
        store.onChange = { [behaviors] in behaviors.flowChanged($0) }
    }

    func cleanup() { removeFlowTestDir(url) }
}

extension FeedEngine {
    /// Same shape as `FeedFlowTests.engine(flows:)`, without flows; publishes are recorded.
    static func testEngine(dir: URL, now: @escaping @Sendable () -> Date, published: Box<[Message]>) -> FeedEngine {
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = false
        let reader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp"))
        return FeedEngine(settings: s, reader: reader, learner: Learner(file: dir.appending(path: "learner/feedback.json")),
                          model: nil, publish: { published.value.append($0) }, pollInterval: .seconds(3600),
                          now: now, publishInterval: .seconds(3600), appName: { _ in nil })
    }

    /// Ingests one item; returns what the feed now shows for its id.
    func testIngest(_ item: RankedItem) async -> [FeedItem] {
        await ingest([item.event])
        return items.filter { $0.id == item.event.id }
    }

    var testRankedIDs: [String] { items.map(\.id) }
    var testRankedTitles: [String] { items.map(\.title) }
}

extension RankedItem {
    static func testItem(id: String, app: String, title: String = "Hi", body: String = "") -> RankedItem {
        let event = ActivityEvent(id: id, source: .macApp, kind: .notification, bundleID: "test.\(app.lowercased())",
                                  appName: app, sender: nil, title: title, body: body, date: .now, grouped: 1)
        return RankedItem(event: event, score: 30, bucket: .normal, summary: body, ruleHit: false, why: nil)
    }
}

extension Prompt {
    static func testPrompt(title: String = "Run ls", body: String? = nil, risk: Risk = .low,
                           expiresIn: TimeInterval = 600) -> Prompt {
        Prompt(source: "openclaw", title: title, body: body,
               options: [Option(id: "allow-once", label: "Allow"), Option(id: "deny", label: "Deny")],
               risk: risk, expiresAt: .now.addingTimeInterval(expiresIn))
    }
}

extension Flow {
    func renamed(_ name: String) -> Flow { var f = self; f.name = name; return f }
}
