import Foundation

/// Read-only memory of earlier events and answers, supplied by the caller so the engine stays pure.
public protocol FlowHistory: Sendable {
    /// Earlier events with the same key inside `within`, not counting the current one.
    func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int
    /// The remembered answer ("allow" / "deny") for this event inside `within`, if any.
    func answer(for event: FlowEvent, within: TimeInterval) -> String?
}

public struct NoHistory: FlowHistory {
    public init() {}
    public func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int { 0 }
    public func answer(for event: FlowEvent, within: TimeInterval) -> String? { nil }
}
