import Foundation

/// The iPhone's copy of the Mac's feed, plus the feedback it couldn't send yet. Kept in
/// UserDefaults so the Activity tab shows the last feed offline and swipes survive a relaunch.
public struct FeedCache: Codable, Sendable, Equatable {
    /// The Mac's snapshot counter for `items`; 0 before the first snapshot.
    public var version: Int
    public var items: [FeedItem]
    /// When `items` arrived (`.distantPast` before the first snapshot).
    public var asOf: Date
    /// Feedback waiting for a connection, oldest first.
    public var queuedFeedback: [Queued]

    public struct Queued: Codable, Sendable, Equatable {
        public var itemId: String
        public var signal: FeedSignal

        public init(itemId: String, signal: FeedSignal) {
            self.itemId = itemId
            self.signal = signal
        }
    }

    /// The most feedback kept while offline; the oldest is dropped beyond this.
    public static let maxQueued = 100
    /// After this long without a snapshot, a lower version means the Mac restarted (its counter
    /// starts again at 1), not a stale frame.
    public static let restartWindow: TimeInterval = 60

    static let defaultsKey = "feedCache"

    public init(version: Int = 0, items: [FeedItem] = [], asOf: Date = .distantPast, queuedFeedback: [Queued] = []) {
        self.version = version
        self.items = items
        self.asOf = asOf
        self.queuedFeedback = queuedFeedback
    }

    public static func load(from defaults: UserDefaults) -> FeedCache {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(FeedCache.self, from: $0) } ?? FeedCache()
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }

    /// Takes a snapshot from the Mac. Strictly newer versions replace the feed; an equal one
    /// never does; an older one only once `restartWindow` has passed since the last snapshot
    /// (the Mac restarted and its counter began again).
    ///
    /// `firstOfConnection`: the first snapshot after a (re)connect is the Mac's current state and
    /// always replaces the feed, whatever its version (the Mac may have restarted and begun
    /// counting again; frames are signed and replay-checked, so it can't be a stale one).
    public mutating func apply(version: Int, items: [FeedItem], now: Date, firstOfConnection: Bool = false) {
        guard !firstOfConnection else {
            self.version = version
            self.items = items
            asOf = now
            return
        }
        let newer = version > self.version
        let restarted = version != self.version && now.timeIntervalSince(asOf) > Self.restartWindow
        guard newer || restarted else { return }
        self.version = version
        self.items = items
        asOf = now
    }

    /// Queues feedback for the next connection, keeping the newest `maxQueued`.
    public mutating func enqueue(_ itemId: String, _ signal: FeedSignal) {
        queuedFeedback.append(Queued(itemId: itemId, signal: signal))
        if queuedFeedback.count > Self.maxQueued {
            queuedFeedback.removeFirst(queuedFeedback.count - Self.maxQueued)
        }
    }
}
