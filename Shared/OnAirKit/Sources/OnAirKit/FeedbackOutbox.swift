import Foundation
import Observation

/// The iPhone's feed and its offline feedback queue: owns the `FeedCache` (saved on every change
/// under the same `feedCache` key), sends swipe feedback now when it can and queues it otherwise,
/// and flushes the queue in order on the next connection.
@MainActor @Observable
public final class FeedbackOutbox {
    public private(set) var cache: FeedCache {
        didSet { cache.save(to: defaults) }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var flushing = false

    /// Loads the cache from `defaults`, or starts from `initial` without saving it (e.g. a
    /// DEBUG sample feed).
    public init(defaults: UserDefaults, initial: FeedCache? = nil) {
        self.defaults = defaults
        cache = initial ?? FeedCache.load(from: defaults)
    }

    public var items: [FeedItem] { cache.items }
    /// When the shown feed arrived from the Mac; nil before the first one.
    public var asOf: Date? { cache.asOf == .distantPast ? nil : cache.asOf }
    public var hasQueued: Bool { !cache.queuedFeedback.isEmpty }

    /// Takes a feed snapshot from the Mac (see `FeedCache.apply`).
    public func apply(version: Int, items: [FeedItem], now: Date, firstOfConnection: Bool) {
        cache.apply(version: version, items: items, now: now, firstOfConnection: firstOfConnection)
    }

    /// Replaces everything, feed and queue (e.g. the pairing was dropped).
    public func replace(with cache: FeedCache) {
        self.cache = cache
    }

    /// Tells the Mac how the user rated `itemId`: now when connected and nothing is waiting,
    /// otherwise with the next connection (at most `FeedCache.maxQueued` wait; the oldest go first).
    public func mark(_ itemId: String, _ signal: FeedSignal, isConnected: Bool,
                     send: @escaping @MainActor (Message) async throws -> Void) {
        guard isConnected, !flushing, cache.queuedFeedback.isEmpty else {
            return cache.enqueue(itemId, signal)
        }
        Task {
            do {
                try await send(.feedback(itemId: itemId, signal: signal))
            } catch {
                cache.enqueue(itemId, signal)
            }
        }
    }

    /// Sends queued feedback in order, stopping at the first failure (the rest wait for the
    /// next connection). Returns how many were sent; 0 when a flush is already running.
    @discardableResult
    public func flush(using send: (Message) async throws -> Void) async -> Int {
        guard !flushing else { return 0 }
        flushing = true
        defer { flushing = false }
        var sent = 0
        while let next = cache.queuedFeedback.first {
            do {
                try await send(.feedback(itemId: next.itemId, signal: next.signal))
            } catch {
                break
            }
            if cache.queuedFeedback.first == next { cache.queuedFeedback.removeFirst() }
            sent += 1
        }
        return sent
    }
}
