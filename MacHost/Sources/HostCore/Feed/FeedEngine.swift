import Foundation
import OnAirFlow
import Observation
import OnAirKit
import os

/// Collects activity (Mac notifications, approvals, agent turns), runs the three ranking stages
/// (rules → optional on-device model → learned weights), keeps the top `memoryLimit` items and
/// publishes a capped snapshot at most once per `publishInterval`.
///
/// Privacy: logs carry counts and ids only, never titles, bodies or sender keys.
@MainActor @Observable
public final class FeedEngine {
    public static let memoryLimit = 200
    public static let snapshotLimit = 50
    public static let publishInterval: Duration = .seconds(1)
    public static let maxBackoff: Duration = .seconds(60)
    /// First retry delay after a reader failure; doubles up to `maxBackoff`.
    public static let initialBackoff: Duration = .seconds(3)

    /// Ranked, highest first, at most `memoryLimit`.
    public private(set) var items: [FeedItem] = []
    public private(set) var readerProblem: NotificationReader.Failure?
    public private(set) var version: Int = 0
    /// Bundle ids of every Mac app that has sent a notification since OnAir started, counting
    /// those switched off in Preferences (their events never reach `items`).
    public private(set) var seenBundleIDs: Set<String> = []

    /// "Rules only" | "Using Apple on-device model" | "Model unavailable". Computed so it follows
    /// the settings toggle without waiting for the next ingest.
    public var modelStatus: String {
        guard settings.smartRankingEnabled else { return "Rules only" }
        guard isModelAvailable else { return "Model unavailable" }
        return "Using Apple on-device model"
    }

    /// Whether the ranking model can run on this Mac right now, whatever the settings toggle says.
    /// Asked of the engine's own model each time, so it follows the system (a model download
    /// finishing) and is the one answer the UI and `modelStatus` share.
    public var isModelAvailable: Bool { model?.isAvailable ?? false }

    @ObservationIgnored private let settings: FeedSettings
    @ObservationIgnored private let reader: NotificationReader
    @ObservationIgnored private let learner: Learner
    @ObservationIgnored private let model: (any RankingModel)?
    @ObservationIgnored private let publish: @MainActor (Message) -> Void
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let throttle: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let appName: @MainActor (String) -> String?
    @ObservationIgnored private let ranker: Ranker
    /// Feed flows the user enabled. Nil (or no matching flow) leaves ranking untouched.
    @ObservationIgnored public var flowRunner: FlowRunner?
    /// Notifications a hold state keeps off the feed until it releases them as one digest.
    @ObservationIgnored public let held = HeldItems()

    /// The ranked store behind `items` (same order, same ids).
    @ObservationIgnored private var ranked: [RankedItem] = []
    /// Apps attached to approvals and agent events (they carry an icon).
    @ObservationIgnored private var eventApps: [String: SourceApp] = [:]
    @ObservationIgnored private var lastStamp: Date?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lastPublish: ContinuousClock.Instant?
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var hubTask: Task<Void, Never>?
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    /// Set by `stop()`: no publishes until `start()` again (ingest still updates `items`).
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var agentApp: SourceApp?

    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "feed")

    public convenience init(settings: FeedSettings, reader: NotificationReader, learner: Learner,
                            model: (any RankingModel)?, publish: @escaping @MainActor (Message) -> Void,
                            pollInterval: Duration = .seconds(3), now: @escaping @Sendable () -> Date = { .now }) {
        self.init(settings: settings, reader: reader, learner: learner, model: model, publish: publish,
                  pollInterval: pollInterval, now: now, publishInterval: FeedEngine.publishInterval,
                  appName: { SourceApps.resolve(bundleID: $0)?.name })
    }

    /// Test seam: `publishInterval` and the bundle id → app name lookup are injectable.
    init(settings: FeedSettings, reader: NotificationReader, learner: Learner,
         model: (any RankingModel)?, publish: @escaping @MainActor (Message) -> Void,
         pollInterval: Duration, now: @escaping @Sendable () -> Date, publishInterval: Duration,
         appName: @escaping @MainActor (String) -> String?) {
        self.settings = settings
        self.reader = reader
        self.learner = learner
        self.model = model
        self.publish = publish
        self.pollInterval = pollInterval
        self.now = now
        self.throttle = publishInterval
        self.appName = appName
        self.ranker = Ranker(now: now)
    }

    // MARK: - Lifecycle

    /// Starts the notification poller and subscribes to approvals and agent activity.
    /// Calling it again restarts everything. Approvals no longer pending in `hub` (answered while
    /// the engine was stopped) are dropped first.
    public func start(hub: PromptHub, activity: AgentActivity) {
        stop()
        stopped = false
        reader.sweepStaleSnapshots()

        let prompts = hub.events()
        let pending = hub.pending
        dropStalePrompts(keeping: Set(pending.map { Self.promptItemID($0.id) }))
        hubTask = Task { [weak self] in
            for prompt in pending { await self?.handle(.posted(prompt)) }
            for await event in prompts {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }

        let changes = activity.changes()
        agentApp = activity.isWorking ? activity.app : nil
        activityTask = Task { [weak self, weak activity] in
            for await working in changes {
                guard let self, !Task.isCancelled else { return }
                await self.activityChanged(working: working, app: activity?.app)
            }
        }

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.pollOnce() else { return }
                try? await Task.sleep(for: delay)
            }
        }
        Self.log.info("feed engine started")
    }

    /// Cancels the poller, both subscriptions and any pending publish.
    public func stop() {
        stopped = true
        pollTask?.cancel(); pollTask = nil
        hubTask?.cancel(); hubTask = nil
        activityTask?.cancel(); activityTask = nil
        publishTask?.cancel(); publishTask = nil
    }

    private func dropStalePrompts(keeping live: Set<String>) {
        let stale = Set(ranked.map(\.event.id).filter { $0.hasPrefix("prompt:") && !live.contains($0) })
        guard !stale.isEmpty else { return }
        ranked.removeAll { stale.contains($0.event.id) }
        for id in stale { eventApps[id] = nil }
        Self.log.debug("dropped \(stale.count, privacy: .public) stale approvals")
        changed()
    }

    var isRunning: Bool { pollTask != nil || hubTask != nil || activityTask != nil }

    // MARK: - Poller

    /// One poller step. Returns the delay before the next one: `pollInterval` after success
    /// (or no change), otherwise 3 → 6 → … → 60 s.
    @discardableResult
    func pollOnce() async -> Duration {
        let stamp = reader.changeStamp()
        if stamp != nil, stamp == lastStamp, readerProblem == nil { return pollInterval }

        let reader = self.reader
        let after = settings.lastRecId
        // First launch: start from the newest notification, never the whole history. Until the
        // database is readable (no Full Disk Access) the position stays unsaved, so the seed
        // happens on the first successful read instead.
        let seed = !settings.hasStoredPosition
        let at = now()
        let result = await Task.detached { () -> Result<NotificationReader.Batch, NotificationReader.Failure> in
            Result { () throws(NotificationReader.Failure) in
                if seed { return NotificationReader.Batch(events: [], lastRecId: try reader.newestRecId()) }
                return try reader.read(after: after, now: at)
            }
        }.value
        guard !Task.isCancelled else { return pollInterval }

        switch result {
        case .failure(let failure):
            if readerProblem != failure { Self.log.error("notification reader failed: \(String(describing: failure), privacy: .public)") }
            readerProblem = failure
            failures += 1
            return Self.backoff(afterFailures: failures)
        case .success(let batch):
            readerProblem = nil
            failures = 0
            lastStamp = stamp
            settings.lastRecId = batch.lastRecId
            if seed { Self.log.info("notification position seeded") }
            if !batch.events.isEmpty { await ingest(batch.events) }
            return pollInterval
        }
    }

    static func backoff(afterFailures n: Int) -> Duration {
        guard n > 0 else { return initialBackoff }
        var d = initialBackoff
        for _ in 1..<n {
            d = d * 2
            if d >= maxBackoff { return maxBackoff }
        }
        return min(d, maxBackoff)
    }

    // MARK: - Approvals and agents

    func handle(_ event: PromptHub.Event) async {
        switch event {
        case .posted(let prompt):
            let id = Self.promptItemID(prompt.id)
            if let app = prompt.app { eventApps[id] = app }
            await ingest([ActivityEvent(id: id, source: Self.source(forPrompt: prompt.source), kind: .approval,
                                        bundleID: nil, appName: prompt.app?.name, sender: nil,
                                        title: prompt.title, body: prompt.body ?? "", date: now(), grouped: 1)])
        case .closed(let promptID, _):
            remove(id: Self.promptItemID(promptID))
        case .realert:
            break // the prompt is already on the feed
        }
    }

    func activityChanged(working: Bool, app: SourceApp?) async {
        if working {
            agentApp = app ?? agentApp
            return
        }
        let finishedApp = agentApp ?? app
        agentApp = nil
        let name = finishedApp?.name ?? "Agent"
        let id = "agent:\(UUID().uuidString)"
        if let finishedApp { eventApps[id] = finishedApp }
        let source: ActivitySource = name.lowercased().contains("claude") ? .claudeCode : .otherAgent
        await ingest([ActivityEvent(id: id, source: source, kind: .agent, bundleID: nil, appName: finishedApp?.name,
                                    sender: nil, title: "\(name) finished", body: "", date: now(), grouped: 1)])
    }

    /// A one-way message from `onair notify`. Claude Code's own messages count as that source.
    public func notify(_ request: NotifyRequest, app: SourceApp?) async {
        let id = "notify:\(UUID().uuidString)"
        if let app { eventApps[id] = app }
        let isClaude = [app?.name, request.title].contains { $0?.lowercased().contains("claude") == true }
        await ingest([ActivityEvent(
            id: id, source: isClaude ? .claudeCode : .otherAgent, kind: .notification, bundleID: nil,
            appName: app?.name, sender: nil, title: request.title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: request.body ?? "", date: now(), grouped: 1, needsAttention: request.level == .attention)])
    }

    public static func promptItemID(_ id: UUID) -> String { "prompt:\(id.uuidString)" }

    static func source(forPrompt source: String) -> ActivitySource {
        if source == "cli" { return .terminal }
        if source.lowercased().contains("claude") { return .claudeCode }
        return .otherAgent
    }

    // MARK: - Ingest

    /// The current items as dry-run input for the rule editor. In-memory only. These items are
    /// already post-rule: items an enabled rule muted are gone and pinned ones carry the pinned
    /// bucket. Approval prompts are left out; approval rules have their own what-if samples.
    public func recentSamples(limit: Int = 25) -> [DryRunSample] {
        Array(ranked.lazy.filter { !$0.event.id.hasPrefix("prompt:") }.prefix(limit).map(DryRunSample.feed))
    }

    /// Filters, dedupes, ranks and merges `events`. Also what the poller and subscriptions call.
    public func ingest(_ events: [ActivityEvent]) async {
        for id in events.lazy.filter({ $0.source == .macApp }).compactMap(\.bundleID) where !seenBundleIDs.contains(id) {
            seenBundleIDs.insert(id)
        }
        // Held items are on neither list but are known: a re-delivered one must not slip past its hold.
        var seen = Set(ranked.map(\.event.id)).union(events.map(\.id).filter(held.contains))
        var fresh: [ActivityEvent] = []
        for e in events where settings.isEnabled(e) && !seen.contains(e.id) {
            seen.insert(e.id)
            fresh.append(e)
        }
        guard !fresh.isEmpty else { return }

        // Rules, then keep only what could survive the memory cap so the model never sees a backlog.
        let (decidedByFlows, open) = applyFlows(to: fresh.map(ranker.rank))
        var batch = Self.ordered(open).prefix(Self.memoryLimit).map { $0 }

        let learning = settings.learningEnabled
        var biases: [String: Int] = [:]
        if learning {
            for item in batch where item.event.kind != .approval {
                biases[item.event.id] = learner.bias(for: Self.learnerKey(item.event))
            }
        }

        if settings.smartRankingEnabled, isModelAvailable, let model {
            let examples = learning ? learner.examples(limit: 10) : []
            batch = await Self.runModel(model, on: batch, biases: biases, examples: examples)
        }

        for i in batch.indices {
            guard let bias = biases[batch[i].event.id], bias != 0 else { continue }
            batch[i].bucket = batch[i].bucket.shifted(by: bias)
            let app = displayName(for: batch[i].event)
            batch[i].why = bias > 0 ? "You often mark \(app) important" : "You often mark \(app) not important"
        }

        // Items a flow decided skip the learner and the model, and join the batch afterwards.
        batch.append(contentsOf: decidedByFlows)

        // Re-check after the model's suspension point: another ingest may have added the same ids.
        let present = Set(ranked.map(\.event.id))
        batch.removeAll { present.contains($0.event.id) }
        guard !batch.isEmpty else { return }

        ranked = Array(Self.ordered(Self.capUrgent(ranked + batch)).prefix(Self.memoryLimit))
        let kept = Set(ranked.map(\.event.id))
        for item in present.union(batch.map(\.event.id)) where !kept.contains(item) { flowRunner?.states.clear(item) }
        eventApps = eventApps.filter { kept.contains($0.key) }
        Self.log.debug("ingested \(batch.count, privacy: .public) items, holding \(self.ranked.count, privacy: .public)")
        changed()
    }

    /// Off the main actor; everything crossing is Sendable (the bias closure is built here).
    nonisolated private static func runModel(_ model: any RankingModel, on batch: [RankedItem],
                                             biases: [String: Int], examples: [Learner.Event]) async -> [RankedItem] {
        await ModelStage(model: model).apply(to: batch, learnerBias: { biases[$0.event.id] ?? 0 }, examples: examples)
    }

    private func remove(id: String) {
        guard ranked.contains(where: { $0.event.id == id }) else { return }
        ranked.removeAll { $0.event.id == id }
        eventApps[id] = nil
        flowRunner?.states.clear(id)
        changed()
    }

    /// Runs enabled feed flows over freshly ranked items. Returns the items a flow decided (already
    /// adjusted; muted ones are gone) and the rest, which go on to the learner and the model.
    /// Approvals are left to approval flows.
    private func applyFlows(to items: [RankedItem]) -> (decided: [RankedItem], open: [RankedItem]) {
        guard let flowRunner else { return ([], items) }
        var decided: [RankedItem] = [], open: [RankedItem] = []
        for item in items {
            guard item.event.kind != .approval,
                  let decision = flowRunner.decide(FeedFlowStage.flowEvent(for: item), itemID: item.event.id)
            else { open.append(item); continue }
            switch decision.behavior {
            case .mute:
                flowRunner.states.clear(item.event.id) // the state drops it: it never enters the feed
                continue
            case .hold:
                if let node = decision.outcome.newState {
                    held.hold(item, itemID: item.event.id, flow: decision.flow.id, node: node)
                }
                continue
            default:
                break
            }
            if let adjusted = FeedFlowStage.apply(decision.outcome.actions, to: item, flowName: decision.flow.name) {
                decided.append(adjusted)
            } else {
                flowRunner.states.clear(item.event.id) // muted: the item never enters the feed
            }
        }
        return (decided, open)
    }

    /// Puts a digest (or any released item) on the feed, bypassing the flows that produced it.
    func addDigest(_ item: RankedItem) {
        let before = Set(ranked.map(\.event.id))
        ranked = Array(Self.ordered(Self.capUrgent(ranked + [item])).prefix(Self.memoryLimit))
        let kept = Set(ranked.map(\.event.id))
        // Items pushed out by the memory limit no longer rest in a flow state or stay held.
        for id in before where !kept.contains(id) { flowRunner?.states.clear(id); eventApps[id] = nil }
        changed()
    }

    /// A timed flow outcome ("Time passed" link) applied to an item still on the feed. A mute drops it.
    func applyTimed(_ actions: [ActionInvocation], to id: String, flowName: String) {
        guard let index = ranked.firstIndex(where: { $0.event.id == id }) else { return }
        if let adjusted = FeedFlowStage.apply(actions, to: ranked[index], flowName: flowName) {
            ranked[index] = adjusted
            ranked = Self.ordered(Self.capUrgent(ranked))
        } else {
            ranked.remove(at: index)
            eventApps[id] = nil
            flowRunner?.states.clear(id)
        }
        changed()
    }

    /// One digest standing for `items`, dated by the engine's clock.
    func digest(of items: [RankedItem]) -> RankedItem {
        FeedFlowStage.digest(of: items, date: now())
    }

    /// Releases what `flow` holds (`nil`: everything held) now, as one digest. Their states are cleared.
    func releaseHeld(flow: UUID?) {
        let items = flow.map(held.releaseAll(flow:)) ?? held.releaseEverything()
        guard !items.isEmpty else { return }
        for item in items { flowRunner?.states.clear(item.event.id) }
        addDigest(digest(of: items))
        Self.log.debug("released \(items.count, privacy: .public) held items")
    }

    /// The one global URGENT cap: whatever the rules, the model and the learner decided, at most
    /// `ModelStage.urgentCap` non-approval items stay URGENT (highest score first, then newest,
    /// then id); the rest drop to HIGH. Approvals always keep URGENT.
    static func capUrgent(_ items: [RankedItem]) -> [RankedItem] {
        let urgent = items.indices.filter { items[$0].bucket == .urgent && items[$0].event.kind != .approval }
        guard urgent.count > ModelStage.urgentCap else { return items }
        let keep = Set(urgent.sorted {
            let a = items[$0], b = items[$1]
            if a.score != b.score { return a.score > b.score }
            if a.event.date != b.event.date { return a.event.date > b.event.date }
            return a.event.id < b.event.id
        }.prefix(ModelStage.urgentCap))
        var result = items
        for i in urgent where !keep.contains(i) { result[i].bucket = .high }
        return result
    }

    /// Bucket first, then newest first; score and id break ties so the order is stable.
    static func ordered(_ items: [RankedItem]) -> [RankedItem] {
        items.sorted {
            if $0.bucket != $1.bucket { return $0.bucket < $1.bucket }
            if $0.event.date != $1.event.date { return $0.event.date > $1.event.date }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.event.id < $1.event.id
        }
    }

    static func learnerKey(_ e: ActivityEvent) -> String {
        Learner.key(bundleID: e.bundleID, source: e.source.rawValue, sender: e.sender)
    }

    private func displayName(for e: ActivityEvent) -> String {
        if let name = e.appName { return name }
        if let b = e.bundleID { return appName(b) ?? b }
        return e.source.rawValue
    }

    private func feedItem(_ r: RankedItem) -> FeedItem {
        let e = r.event
        let app: SourceApp? = eventApps[e.id] ?? {
            // Mac notifications carry the name only: icons would make every snapshot heavy.
            guard let name = e.appName ?? e.bundleID.flatMap(appName) else { return nil }
            return SourceApp(name: name, icon: nil)
        }()
        let title = e.title.isEmpty ? displayName(for: e) : e.title
        return FeedItem(id: e.id, bucket: r.bucket, source: e.source.rawValue, app: app, title: title,
                        summary: r.summary, date: e.date, why: r.why)
    }

    // MARK: - Publishing

    public func snapshot() -> Message {
        .feed(version: version, items: Array(items.prefix(Self.snapshotLimit)))
    }

    /// What agents reported, newest ranked first. Never the user's own app notifications:
    /// this is what MCP clients (and so a model provider) can read. Icons are dropped: they
    /// are useless to an agent and would push the reply past the socket's line limit.
    public func agentItems(limit: Int = 20) -> [FeedItem] {
        items.lazy.filter { $0.source != ActivitySource.macApp.rawValue }.prefix(limit).map { item in
            var item = item
            item.app = item.app.map { SourceApp(name: $0.name, icon: nil) }
            return item
        }
    }

    private func changed() {
        items = ranked.map(feedItem)
        version += 1
        schedulePublish()
    }

    /// Sends now if the last send is at least `publishInterval` old, otherwise once at that
    /// boundary with whatever is current then (coalescing every change in between).
    private func schedulePublish() {
        guard !stopped else { return }
        guard publishTask == nil else { return }
        let current = ContinuousClock.now
        if let last = lastPublish, current - last < throttle {
            let wait = throttle - (current - last)
            publishTask = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                self.publishTask = nil
                self.publishNow()
            }
        } else {
            publishNow()
        }
    }

    private func publishNow() {
        lastPublish = .now
        publish(snapshot())
    }

    /// Test seam: sends a pending (throttled) publish immediately.
    func flushPendingPublish() {
        guard let task = publishTask else { return }
        task.cancel()
        publishTask = nil
        publishNow()
    }

    var hasPendingPublish: Bool { publishTask != nil }

    // MARK: - Feedback

    /// Records the phone's rating. Unknown (aged-out) ids are ignored. Never removes the item:
    /// the phone hides dismissed / not-important items itself.
    public func feedback(itemId: String, signal: FeedSignal) {
        guard let item = ranked.first(where: { $0.event.id == itemId }) else {
            Self.log.debug("feedback for unknown item ignored")
            return
        }
        guard settings.learningEnabled else { return }
        learner.record(key: Self.learnerKey(item.event), signal: signal)
        Self.log.debug("feedback recorded: \(signal.rawValue, privacy: .public)")
    }
}
