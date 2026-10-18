import Foundation
import Testing
import OnAirKit
@testable import HostCore

@MainActor
struct FeedEngineTests {
    func engine(smart: Bool = false, model: (any RankingModel)? = nil, publish: @escaping @MainActor (Message) -> Void = { _ in })
        -> (FeedEngine, FeedSettings, Learner) {
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = smart
        let l = Learner(file: FileManager.default.temporaryDirectory.appending(path: "learner-\(UUID().uuidString)/feedback.json"))
        let e = FeedEngine(settings: s, reader: NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp")),
                           learner: l, model: model, publish: publish, pollInterval: .seconds(3600))
        return (e, s, l)
    }
    /// Deterministic variant: injectable reader, throttle and app names (no NSWorkspace lookups).
    func testEngine(reader: NotificationReader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp")),
                    throttle: Duration = .seconds(3600), publish: @escaping @MainActor (Message) -> Void = { _ in })
        -> (FeedEngine, FeedSettings, Learner) {
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = false
        let l = Learner(file: FileManager.default.temporaryDirectory.appending(path: "learner-\(UUID().uuidString)/feedback.json"))
        let e = FeedEngine(settings: s, reader: reader, learner: l, model: nil, publish: publish,
                           pollInterval: .seconds(3600), now: { .now }, publishInterval: throttle,
                           appName: { $0 == "com.apple.mail" ? "Mail" : nil })
        return (e, s, l)
    }
    @Test func startSweepsSnapshotsLeftByACrash() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "wc-sweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: root)
        let stale = reader.snapshotRoot.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: stale.path)
        let (e, _, _) = testEngine(reader: reader)
        e.start(hub: PromptHub(), activity: AgentActivity())
        defer { e.stop() }
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }
    func ev(_ id: String, _ src: ActivitySource = .macApp, kind: ActivityEvent.Kind = .notification, app: String = "com.apple.mail", title: String = "hi") -> ActivityEvent {
        ActivityEvent(id: id, source: src, kind: kind, bundleID: app, appName: "Mail", sender: nil, title: title, body: "body", date: .now, grouped: 1)
    }
    /// Lets other main-actor tasks run (stream delivery) without sleeping.
    func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    // MARK: - Global URGENT cap

    func urgentEvent(_ id: String, minutesOld: Double = 0, app: String = "com.apple.MobileSMS") -> ActivityEvent {
        ActivityEvent(id: id, source: .macApp, kind: .notification, bundleID: app, appName: nil, sender: nil,
                      title: "urgent", body: "body", date: Date.now.addingTimeInterval(-minutesOld * 60), grouped: 1)
    }
    @Test func urgentCapHoldsAcrossTheFeedAndSparesApprovals() async {
        let (e, _, _) = engine()
        // Rules alone score Messages 60 + keyword 25 = 85 (urgent); older ones score a bit lower.
        await e.ingest((0..<5).map { urgentEvent("m\($0)", minutesOld: Double($0)) })
        await e.ingest([ev("ap1", .terminal, kind: .approval), ev("ap2", .claudeCode, kind: .approval)])
        await e.ingest([urgentEvent("late", minutesOld: 20)])
        let urgent = e.items.filter { $0.bucket == .urgent }
        #expect(urgent.filter { $0.id.hasPrefix("ap") }.count == 2)
        #expect(Set(urgent.filter { !$0.id.hasPrefix("ap") }.map(\.id)) == ["m0", "m1", "m2"])
        #expect(e.items.first { $0.id == "m3" }?.bucket == .high && e.items.first { $0.id == "late" }?.bucket == .high)
    }
    @Test func learnerPlusOneCannotPushAFourthIntoUrgent() async {
        let (e, _, l) = engine()
        for _ in 0..<8 { l.record(key: Learner.key(bundleID: "com.apple.mail", source: "macApp", sender: nil), signal: .important) }
        await e.ingest((0..<3).map { urgentEvent("m\($0)", minutesOld: Double($0)) })
        // Mail 45 + keyword 25 = 70 (high); the learned +1 would make it urgent.
        await e.ingest([urgentEvent("mail", app: "com.apple.mail")])
        let urgent = e.items.filter { $0.bucket == .urgent }.map(\.id)
        #expect(urgent.count == 3)
        #expect(e.items.first { $0.id == "mail" }?.bucket == .high)
    }

    // MARK: - Brief tests

    @Test func ranksAndOrdersUrgentFirstAndDedupes() async {
        let (e, _, _) = engine()
        await e.ingest([ev("1"), ev("2", .terminal, kind: .approval), ev("1")])
        #expect(e.items.map(\.id) == ["2", "1"] && e.items[0].bucket == .urgent)
    }
    @Test func disabledSourcesAreDropped() async {
        let (e, s, _) = engine(); s.setApp("com.apple.mail", enabled: false)
        await e.ingest([ev("1")]); #expect(e.items.isEmpty)
    }
    @Test func keepsAtMost200InMemoryAndSnapshotsAtMost50() async {
        let (e, _, _) = engine()
        await e.ingest((0..<260).map { ev("\($0)") })
        #expect(e.items.count == 200)
        guard case .feed(_, let top) = e.snapshot() else { Issue.record("no feed"); return }
        #expect(top.count == 50)
    }
    @Test func learnedBiasMovesOneBucketOnly() async {
        let (e, _, l) = engine()
        for _ in 0..<8 { l.record(key: Learner.key(bundleID: "com.apple.mail", source: "macApp", sender: nil), signal: .important) }
        await e.ingest([ev("1")])
        let base = Ranker().rank(ev("1")).bucket
        #expect(e.items[0].bucket == base.shifted(by: 1) && e.items[0].why != nil)
    }
    @Test func modelFailureFallsBackToRules() async {
        let (e, _, _) = engine(smart: true, model: FakeRankingModel { _, _ in throw URLError(.timedOut) })
        await e.ingest([ev("1")])
        #expect(e.items.count == 1)
    }
    @Test func feedbackForAnAgedOutItemIsIgnored() async {                // Review Focus 5
        let (e, _, l) = engine()
        e.feedback(itemId: "never-existed", signal: .important)
        #expect(l.eventCount == 0)
    }
    @Test func publishesAtMostOncePerSecond() async throws {
        let sent = Box<Int>(0)
        let (e, _, _) = engine(publish: { _ in sent.value += 1 })
        for i in 0..<20 { await e.ingest([ev("\(i)")]) }
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(sent.value <= 2)
    }

    // MARK: - Approvals always shown (ledger: Task 4 deferred)

    @Test func approvalsAreShownEvenWhenEverySourceIsOff() async {
        let (e, s, _) = testEngine()
        s.terminalEnabled = false; s.claudeCodeEnabled = false; s.otherAgentsEnabled = false; s.macAppsEnabled = false
        s.setApp("com.apple.mail", enabled: false)
        await e.ingest([ev("a", .terminal, kind: .approval), ev("b", .claudeCode, kind: .approval),
                        ev("c", .otherAgent, kind: .approval), ev("d", .macApp, kind: .approval), ev("n")])
        #expect(Set(e.items.map(\.id)) == ["a", "b", "c", "d"])
        #expect(e.items.allSatisfy { $0.bucket == .urgent })
    }

    @Test func hubApprovalsAppearWhenSourcesAreOffAndLeaveWhenClosed() async {
        let (e, s, _) = testEngine()
        s.terminalEnabled = false; s.claudeCodeEnabled = false; s.otherAgentsEnabled = false; s.macAppsEnabled = false
        let hub = PromptHub()
        e.start(hub: hub, activity: AgentActivity())
        defer { e.stop() }
        let prompt = Prompt(source: "cli", title: "Deploy?", options: [Option(id: "y", label: "Yes")],
                            expiresAt: .now + 3600, app: SourceApp(name: "Terminal", icon: Data([1])))
        let waiter = Task { await hub.post(prompt) }
        let id = FeedEngine.promptItemID(prompt.id)
        #expect(await until { e.items.contains { $0.id == id } })
        let item = e.items.first { $0.id == id }
        #expect(item?.source == "terminal" && item?.bucket == .urgent && item?.app?.name == "Terminal" && item?.title == "Deploy?")
        hub.cancel(prompt.id)
        _ = await waiter.value
        #expect(await until { e.items.isEmpty })
    }

    @Test func promptsPendingBeforeStartAreIngested() async {
        let (e, _, _) = testEngine()
        let hub = PromptHub()
        let prompt = Prompt(source: "claude-code", title: "Run tests?", options: [Option(id: "y", label: "Yes")], expiresAt: .now + 3600)
        let waiter = Task { await hub.post(prompt) }
        #expect(await until { !hub.pending.isEmpty })
        e.start(hub: hub, activity: AgentActivity())
        defer { e.stop() }
        #expect(await until { e.items.first?.id == FeedEngine.promptItemID(prompt.id) })
        #expect(e.items.first?.source == "claudeCode")
        hub.cancel(prompt.id)
        _ = await waiter.value
    }

    @Test func promptSourceMapping() {
        #expect(FeedEngine.source(forPrompt: "cli") == .terminal)
        #expect(FeedEngine.source(forPrompt: "claude-code") == .claudeCode)
        #expect(FeedEngine.source(forPrompt: "Claude") == .claudeCode)
        #expect(FeedEngine.source(forPrompt: "agent") == .otherAgent)
        #expect(FeedEngine.source(forPrompt: "openclaw") == .otherAgent)
    }

    // MARK: - Agent activity

    @Test func agentFinishingAddsAnItem() async {
        let (e, s, _) = testEngine()
        s.otherAgentsEnabled = true
        await e.activityChanged(working: true, app: SourceApp(name: "Claude", icon: nil))
        #expect(e.items.isEmpty)
        await e.activityChanged(working: false, app: nil)
        #expect(e.items.count == 1)
        #expect(e.items.first?.title == "Claude finished" && e.items.first?.source == "claudeCode")
        await e.activityChanged(working: true, app: SourceApp(name: "Cursor", icon: nil))
        await e.activityChanged(working: false, app: nil)
        #expect(e.items.contains { $0.title == "Cursor finished" && $0.source == "otherAgent" })
    }

    @Test func agentActivityStreamDrivesTheFeed() async {
        let (e, _, _) = testEngine()
        let activity = AgentActivity()
        e.start(hub: PromptHub(), activity: activity)
        defer { e.stop() }
        activity.report(id: "s1", working: true, app: SourceApp(name: "Claude", icon: nil))
        for _ in 0..<50 { await Task.yield() }
        activity.report(id: "s1", working: false)
        #expect(await until { e.items.contains { $0.title == "Claude finished" } })
    }

    @Test func otherAgentFinishIsDroppedWhenOtherAgentsAreOff() async {
        let (e, _, _) = testEngine()   // otherAgentsEnabled defaults to false
        await e.activityChanged(working: true, app: SourceApp(name: "Cursor", icon: nil))
        await e.activityChanged(working: false, app: nil)
        #expect(e.items.isEmpty)
    }

    // MARK: - Stop

    @Test func stopCancelsSubscriptionsAndPublishing() async {
        let sent = Box<Int>(0)
        let (e, _, _) = testEngine(publish: { _ in sent.value += 1 })
        let hub = PromptHub()
        e.start(hub: hub, activity: AgentActivity())
        #expect(e.isRunning)
        await e.ingest([ev("1")])
        await e.ingest([ev("2")])          // throttled: pending
        #expect(sent.value == 1 && e.hasPendingPublish)
        e.stop()
        #expect(!e.isRunning && !e.hasPendingPublish)
        let prompt = Prompt(source: "cli", title: "x", options: [Option(id: "y", label: "Y")], expiresAt: .now + 3600)
        let waiter = Task { await hub.post(prompt) }
        for _ in 0..<200 { await Task.yield() }
        #expect(!e.items.contains { $0.id == FeedEngine.promptItemID(prompt.id) })
        #expect(sent.value == 1)
        hub.cancel(prompt.id)
        _ = await waiter.value
    }

    // MARK: - Publishing (deterministic)

    @Test func publishCoalescesIntoOneTrailingSnapshot() async {
        var messages: [Message] = []
        let (e, _, _) = testEngine(publish: { messages.append($0) })
        for i in 0..<20 { await e.ingest([ev("\(i)")]) }
        #expect(messages.count == 1)
        #expect(e.hasPendingPublish)
        e.flushPendingPublish()
        #expect(messages.count == 2)
        guard case .feed(let v, let items) = messages.last else { Issue.record("no feed"); return }
        #expect(v == e.version && v == 20 && items.count == 20)
        #expect(!e.hasPendingPublish)
    }

    @Test func snapshotCarriesVersionAndNameOnlyApps() async {
        let (e, _, _) = testEngine()
        let raw = ActivityEvent(id: "r", source: .macApp, kind: .notification, bundleID: "com.apple.mail", appName: nil,
                                sender: "Ann", title: "", body: "Lunch?", date: .now, grouped: 1)
        await e.ingest([raw])
        guard case .feed(let v, let items) = e.snapshot() else { Issue.record("no feed"); return }
        #expect(v == 1)
        #expect(items.first?.app == SourceApp(name: "Mail", icon: nil))
        #expect(items.first?.title == "Mail" && items.first?.summary == "Lunch?" && items.first?.source == "macApp")
        await e.ingest([raw])             // duplicate: no change, no version bump
        #expect(e.version == 1)
    }

    // MARK: - Feedback

    @Test func feedbackRecordsAndNeverRemoves() async {
        let (e, s, l) = testEngine()
        await e.ingest([ev("1")])
        e.feedback(itemId: "1", signal: .dismissed)
        e.feedback(itemId: "1", signal: .notImportant)
        #expect(l.eventCount == 2 && e.items.map(\.id) == ["1"])
        s.learningEnabled = false
        e.feedback(itemId: "1", signal: .important)
        #expect(l.eventCount == 2)
    }

    @Test func learningOffIgnoresBias() async {
        let (e, s, l) = testEngine()
        s.learningEnabled = false
        for _ in 0..<8 { l.record(key: Learner.key(bundleID: "com.apple.mail", source: "macApp", sender: nil), signal: .important) }
        await e.ingest([ev("1")])
        #expect(e.items[0].bucket == Ranker().rank(ev("1")).bucket && e.items[0].why == nil)
    }

    @Test func negativeBiasExplainsItself() async {
        let (e, _, l) = testEngine()
        for _ in 0..<8 { l.record(key: Learner.key(bundleID: "com.apple.mail", source: "macApp", sender: nil), signal: .notImportant) }
        await e.ingest([ev("1")])
        #expect(e.items[0].bucket == Ranker().rank(ev("1")).bucket.shifted(by: -1))
        #expect(e.items[0].why == "You often mark Mail not important")
    }

    // MARK: - Model

    @Test func modelNudgeApplies() async {
        let (e, _, _) = engine(smart: true, model: FakeRankingModel { batch, _ in
            batch.map { ModelOutput(id: $0.id, nudge: -1, summary: "short") }
        })
        await e.ingest([ev("1")])
        #expect(e.items[0].bucket == Ranker().rank(ev("1")).bucket.shifted(by: -1) && e.items[0].summary == "short")
    }

    @Test func modelStatusFollowsSettings() {
        let (rules, _, _) = engine(smart: false, model: FakeRankingModel { _, _ in [] })
        #expect(rules.modelStatus == "Rules only")
        let (on, s, _) = engine(smart: true, model: FakeRankingModel { _, _ in [] })
        #expect(on.modelStatus == "Using Apple on-device model")
        s.smartRankingEnabled = false
        #expect(on.modelStatus == "Rules only")
        let (off, _, _) = engine(smart: true, model: FakeRankingModel(isAvailable: false) { _, _ in [] })
        #expect(off.modelStatus == "Model unavailable")
        let (none, _, _) = engine(smart: true, model: nil)
        #expect(none.modelStatus == "Model unavailable")
        #expect(!none.isModelAvailable)
    }

    /// A model whose availability changes at runtime (say, its download finishes).
    final class FlippingModel: RankingModel, @unchecked Sendable {
        private let lock = NSLock()
        private var available = false
        var isAvailable: Bool {
            get { lock.withLock { available } }
            set { lock.withLock { available = newValue } }
        }
        func adjust(_ batch: [ModelInput], examples: [Learner.Event]) async throws -> [ModelOutput] { [] }
    }

    @Test func modelAvailabilityFollowsTheModelAndAgreesWithStatus() {
        let model = FlippingModel()
        let (e, s, _) = engine(smart: true, model: model)
        #expect(!e.isModelAvailable && e.modelStatus == "Model unavailable")
        model.isAvailable = true
        #expect(e.isModelAvailable && e.modelStatus == "Using Apple on-device model")
        s.smartRankingEnabled = false
        #expect(e.isModelAvailable && e.modelStatus == "Rules only") // availability ignores the toggle
        model.isAvailable = false
        #expect(!e.isModelAvailable)
    }

    // MARK: - Poller

    @Test func readerFailureBacksOffAndRecordsTheProblem() async {
        let (e, _, _) = testEngine()
        var delays: [Duration] = []
        for _ in 0..<7 { delays.append(await e.pollOnce()) }
        #expect(e.readerProblem == .noAccess)
        #expect(delays == [3, 6, 12, 24, 48, 60, 60].map { .seconds($0) })
    }

    @Test func pollerReadsNewRowsAndResetsBackoff() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = Date.now.timeIntervalSinceReferenceDate
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "A", body: "one", delivered: t - 60, raw: nil),
            (app: "com.tinyspeck.slackmacgap", title: "B", body: "two", delivered: t - 30, raw: nil),
        ])
        let (e, s, _) = testEngine(reader: NotificationReader(directory: dir, tempRoot: dir.appending(path: "tmp")))
        s.lastRecId = 0 // a saved position: not a first launch

        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.readerProblem == nil && s.lastRecId == 2 && e.items.count == 2)
        let v = e.version
        // Unchanged stamp: no read, no change.
        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.version == v)
    }

    @Test func backoffResetsAfterSuccess() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (e, s, _) = testEngine(reader: NotificationReader(directory: dir, tempRoot: dir.appending(path: "tmp")))
        s.lastRecId = 0 // a saved position: not a first launch
        #expect(await e.pollOnce() == .seconds(3))
        #expect(await e.pollOnce() == .seconds(6))
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "A", body: "one", delivered: Date.now.timeIntervalSinceReferenceDate, raw: nil),
        ])
        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.readerProblem == nil && e.items.count == 1)
    }

    @Test func firstLaunchStartsFromTheNewestNotification() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = Date.now.timeIntervalSinceReferenceDate
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "Old A", body: "one", delivered: t - 600, raw: nil),
            (app: "com.tinyspeck.slackmacgap", title: "Old B", body: "two", delivered: t - 300, raw: nil),
        ])
        let (e, s, _) = testEngine(reader: NotificationReader(directory: dir, tempRoot: dir.appending(path: "tmp")))
        #expect(!s.hasStoredPosition)

        #expect(await e.pollOnce() == .seconds(3600))
        #expect(s.hasStoredPosition && s.lastRecId == 2)
        #expect(e.items.isEmpty && e.readerProblem == nil)

        // Only what arrives afterwards reaches the feed.
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "New", body: "three", delivered: t, raw: nil),
        ])
        try FileManager.default.setAttributes([.modificationDate: Date.now + 5], ofItemAtPath: dir.appending(path: "db").path)
        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.items.map(\.title) == ["New"] && s.lastRecId == 3)
    }

    @Test func firstLaunchWithoutAccessKeepsNoPositionUntilReadable() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (e, s, _) = testEngine(reader: NotificationReader(directory: dir, tempRoot: dir.appending(path: "tmp")))

        #expect(await e.pollOnce() == .seconds(3))
        #expect(e.readerProblem == .noAccess && s.lastRecId == 0 && !s.hasStoredPosition)

        // Access arrives later (e.g. Full Disk Access granted): seed then, still skipping history.
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "Old", body: "one", delivered: Date.now.timeIntervalSinceReferenceDate, raw: nil),
        ])
        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.readerProblem == nil && s.hasStoredPosition && s.lastRecId == 1 && e.items.isEmpty)
    }

    @Test func savedPositionIsNeverReseeded() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try NotificationDB.make(in: dir, rows: [
            (app: "com.apple.mail", title: "A", body: "one", delivered: Date.now.timeIntervalSinceReferenceDate - 60, raw: nil),
            (app: "com.tinyspeck.slackmacgap", title: "B", body: "two", delivered: Date.now.timeIntervalSinceReferenceDate, raw: nil),
        ])
        let (e, s, _) = testEngine(reader: NotificationReader(directory: dir, tempRoot: dir.appending(path: "tmp")))
        s.lastRecId = 1
        #expect(await e.pollOnce() == .seconds(3600))
        #expect(e.items.map(\.title) == ["B"] && s.lastRecId == 2)
    }

    // MARK: - Restart

    @Test func startDropsApprovalsNoLongerPending() async {
        let (e, _, _) = testEngine()
        let hub = PromptHub()
        let live = Prompt(source: "cli", title: "Still waiting", options: [Option(id: "y", label: "Yes")], expiresAt: .now + 3600)
        let waiter = Task { await hub.post(live) }
        #expect(await until { !hub.pending.isEmpty })
        let staleID = FeedEngine.promptItemID(UUID())
        let liveID = FeedEngine.promptItemID(live.id)
        // Left over from before a restart: one answered meanwhile, one still pending, one notification.
        await e.ingest([ev(staleID, .terminal, kind: .approval, title: "Answered"),
                        ev(liveID, .terminal, kind: .approval, title: "Still waiting"),
                        ev("rec:1")])
        let v = e.version

        e.start(hub: hub, activity: AgentActivity())
        defer { e.stop() }
        #expect(!e.items.contains { $0.id == staleID })
        #expect(e.items.contains { $0.id == liveID } && e.items.contains { $0.id == "rec:1" })
        #expect(e.version == v + 1)
        hub.cancel(live.id)
        _ = await waiter.value
    }

    @Test func startWithNothingStaleLeavesTheFeedAlone() async {
        let (e, _, _) = testEngine()
        await e.ingest([ev("rec:1")])
        let v = e.version
        e.start(hub: PromptHub(), activity: AgentActivity())
        defer { e.stop() }
        #expect(e.version == v && e.items.map(\.id) == ["rec:1"])
    }

    // MARK: - Host wiring (end to end through a real SessionRouter, wired as Host does)

    @Test func engineWiredToRouterServesPhonesOnlyAndLearnsFromPhoneFeedback() async {
        let h = await Harness.paired(watch: true, phone: true)
        let (e, _, learner) = testEngine(throttle: .zero, publish: { [weak router = h.router] in router?.publishFeed($0) })
        h.router.feedProvider = { [e] in e.snapshot() }
        h.router.onFeedback = { [e] id, signal in e.feedback(itemId: id, signal: signal) }
        e.start(hub: h.hub, activity: AgentActivity())
        defer { e.stop() }

        func feedIds(_ d: RoleTestDevice) -> [[String]] {
            d.received.compactMap { if case .feed(_, let items) = $0 { items.map(\.id) } else { nil } }
        }
        let prompt = makePrompt()
        h.hub.postDetached(prompt)
        let id = FeedEngine.promptItemID(prompt.id)
        #expect(await eventually { feedIds(h.phone).contains { $0.contains(id) } })
        #expect(feedIds(h.watch).isEmpty)

        // A phone's sync is answered with the engine's current snapshot.
        let before = feedIds(h.phone).count
        h.phone.send(.sync)
        #expect(await eventually { feedIds(h.phone).count > before })
        #expect(feedIds(h.phone).last == e.items.map(\.id))

        // Phone ratings reach the learner; a watch's are refused by the router.
        await e.ingest([ev("rec:1")])
        h.phone.send(.feedback(itemId: "rec:1", signal: .important))
        h.watch.send(.feedback(itemId: "rec:1", signal: .important))
        #expect(await eventually { learner.eventCount == 1 })
        #expect(await eventually { h.watch.receivedError(code: "wrong_role") })
        #expect(learner.eventCount == 1)
        #expect(feedIds(h.watch).isEmpty)
        h.hub.cancel(prompt.id)
    }

    @Test func backoffSchedule() {
        #expect(FeedEngine.backoff(afterFailures: 1) == .seconds(3))
        #expect(FeedEngine.backoff(afterFailures: 5) == .seconds(48))
        #expect(FeedEngine.backoff(afterFailures: 6) == FeedEngine.maxBackoff)
        #expect(FeedEngine.backoff(afterFailures: 100) == FeedEngine.maxBackoff)
    }

    // MARK: - onair notify

    @Test func notifyLandsInTheFeedAsClaudeAndAttentionRanksUrgent() async {
        let (e, _, _) = engine()
        await e.notify(NotifyRequest(title: "Claude needs you", body: "Permission", level: .attention), app: nil)
        await e.notify(NotifyRequest(title: "Claude finished a step"), app: nil)
        let attention = e.items.first { $0.title == "Claude needs you" }
        let info = e.items.first { $0.title == "Claude finished a step" }
        #expect(attention?.source == "claudeCode")
        #expect(attention?.bucket == .urgent)
        #expect(attention?.why == "Needs you")
        #expect(info?.bucket != .urgent)
    }

    @Test func agentItemsNeverIncludeMacAppNotifications() async {
        let (e, _, _) = engine()
        await e.ingest([ev("mail1", .macApp), ev("t1", .terminal, kind: .agent, app: "x")])
        await e.notify(NotifyRequest(title: "Claude says hi"), app: nil)
        let ids = e.agentItems().map(\.source)
        #expect(!ids.contains("macApp"))
        #expect(ids.count == 2)
    }

    @Test func agentItemsStayFarBelowTheSocketLineLimit() async {
        let (e, _, _) = engine()
        let icon = Data(repeating: 7, count: 8_000)
        for i in 0..<20 {
            await e.notify(NotifyRequest(title: "Claude \(i)", body: String(repeating: "b", count: 900)),
                           app: SourceApp(name: "Claude", icon: icon))
        }
        let reply = try? JSONEncoder().encode(FeedReply(items: e.agentItems()))
        #expect(e.agentItems().count == 20)
        #expect((reply?.count ?? .max) < LocalSocket.maxLine)
        #expect(e.agentItems().allSatisfy { $0.app?.icon == nil })
    }

    @Test func notifyValidation() {
        #expect(NotifyRequest(title: "ok").problem == nil)
        #expect(NotifyRequest(title: "   ").problem != nil)
        #expect(NotifyRequest(title: String(repeating: "t", count: 201)).problem != nil)
        #expect(NotifyRequest(title: "t", body: String(repeating: "b", count: 1001)).problem != nil)
    }
}
