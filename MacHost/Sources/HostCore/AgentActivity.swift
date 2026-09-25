import Foundation
import Observation
import WatchClawKit

/// Whether any agent on this Mac is busy, as reported by `watchclaw activity working|idle`
/// (typically from agent hooks: prompt submitted → working, turn finished → idle).
///
/// Each reporter id (e.g. an agent session id) counts separately; the Mac is working while any
/// of them is. A report expires after `ttl`, so an agent that dies before reporting idle can't
/// leave the watch showing "working" forever.
@MainActor @Observable
public final class AgentActivity {
    public private(set) var isWorking = false
    /// The app of the most recent "working" report still in effect, if it named one.
    public var app: SourceApp? {
        deadlines.max { $0.value < $1.value }.flatMap { apps[$0.key] }
    }

    @ObservationIgnored private let ttl: Duration
    @ObservationIgnored private var deadlines: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var apps: [String: SourceApp] = [:]
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<Bool>.Continuation] = [:]

    public init(ttl: Duration = .seconds(600)) {
        self.ttl = ttl
    }

    /// Live stream of `isWorking` changes (not the current value; read `isWorking` for that).
    public func changes() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { _ in Task { @MainActor [weak self] in self?.subscribers[id] = nil } }
        return stream
    }

    /// `working` starts or refreshes `id`'s report; idle ends it.
    public func report(id: String, working: Bool, app: SourceApp? = nil) {
        if working {
            deadlines[id] = .now + ttl
            apps[id] = app
        } else {
            deadlines[id] = nil
            apps[id] = nil
        }
        update()
    }

    /// Drops expired reports, publishes a change, and schedules the next expiry.
    private func update() {
        let now = ContinuousClock.now
        deadlines = deadlines.filter { $0.value > now }
        apps = apps.filter { deadlines[$0.key] != nil }
        let working = !deadlines.isEmpty
        if working != isWorking {
            isWorking = working
            for subscriber in subscribers.values { subscriber.yield(working) }
        }
        expiry?.cancel()
        expiry = nil
        if let next = deadlines.values.min() {
            expiry = Task { [weak self] in
                try? await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.update()
            }
        }
    }
}
