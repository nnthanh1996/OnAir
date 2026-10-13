import CryptoKit
import Foundation
import OnAirFlow
import os

/// How often the same app or sender showed up lately. In memory only; keys are salted hashes, no
/// names are kept. Events older than 24 h are dropped on every write. A restart clears it.
public final class RepeatCounter: Sendable {
    static let horizon: TimeInterval = 24 * 3600
    private let state = OSAllocatedUnfairLock(initialState: [String: [Date]]())
    private let salt = UUID().uuidString
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { .now }) { self.now = now }

    public func record(_ event: FlowEvent) {
        let t = now()
        let cutoff = t.addingTimeInterval(-Self.horizon)
        let keys = ["app", "sender"].compactMap { key(by: $0, event) }
        state.withLock { s in
            for k in s.keys { s[k] = s[k]?.filter { $0 >= cutoff } }
            s = s.filter { !$0.value.isEmpty }
            for k in keys { s[k, default: []].append(t) }
        }
    }

    /// Recorded events with the same app (or sender) inside `within`.
    public func count(by: String, event: FlowEvent, within: TimeInterval) -> Int {
        guard let k = key(by: by, event) else { return 0 }
        let cutoff = now().addingTimeInterval(-within)
        return state.withLock { $0[k]?.filter { $0 >= cutoff }.count ?? 0 }
    }

    private func key(by: String, _ event: FlowEvent) -> String? {
        let value = by == "sender" ? event.sender : (event.app ?? event.bundleID)
        guard let value = value?.lowercased(), !value.isEmpty else { return nil }
        return SHA256.hash(data: Data((salt + "\(event.scope)" + by + "|" + value).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
