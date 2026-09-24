import Foundation

/// Rejects stale frames and reused nonces. One instance per receiving side.
///
/// A nonce only needs to be remembered while its timestamp is still inside the
/// window; anything older is already rejected by the freshness check, so the
/// cache is bounded by (message rate × 2 × window).
public struct ReplayGuard: Sendable {
    public enum Failure: Error, Equatable {
        case stale
        case replayed
    }

    public let window: TimeInterval
    private var seen: [Data: Date] = [:]

    public init(window: TimeInterval = 30) {
        self.window = window
    }

    public mutating func check(_ envelope: Envelope, now: Date = .now) throws {
        guard abs(now.timeIntervalSince(envelope.ts)) <= window else { throw Failure.stale }
        seen = seen.filter { now.timeIntervalSince($0.value) <= window }
        guard seen[envelope.nonce] == nil else { throw Failure.replayed }
        seen[envelope.nonce] = envelope.ts
    }
}
