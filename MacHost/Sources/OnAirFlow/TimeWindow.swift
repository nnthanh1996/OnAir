import Foundation

/// What a Time window block means: optional days of the week and an optional range of hours.
/// Engine, validator, captions and the editor all read it, so the rules live here once.
public struct TimeWindow: Equatable, Sendable {
    public static let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    struct Hours: Equatable, Sendable { let from: Int, to: Int }

    /// Indices into `dayNames` (Monday = 0). Nil = every day.
    let days: Set<Int>?
    /// Nil = all day.
    let hours: Hours?

    /// Nil when the node's time settings are not valid: one hour without the other, equal hours,
    /// or an empty, unknown or repeated day list.
    public init?(_ node: Node) {
        switch (node.int("from"), node.int("to")) {
        case (nil, nil): hours = nil
        case let (from?, to?):
            guard from != to else { return nil }
            hours = Hours(from: from, to: to)
        default: return nil
        }
        if let raw = node.params["days"] {
            guard case .list(let names) = raw, !names.isEmpty else { return nil }
            let indices = names.compactMap { Self.dayNames.firstIndex(of: $0) }
            guard indices.count == names.count, Set(indices).count == indices.count else { return nil }
            days = Set(indices)
        } else {
            days = nil
        }
    }

    /// A window that crosses midnight belongs to the day it starts on, so after midnight the
    /// previous day is the one that must be listed. The weekday comes from `calendar` at `date`
    /// using fixed weekday numbers (Sunday = 1), never `firstWeekday`.
    public func matches(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        var owner = (calendar.component(.weekday, from: date) + 5) % 7   // Mon = 0 … Sun = 6
        if let hours {
            if hours.from < hours.to {
                guard hours.from <= hour, hour < hours.to else { return false }
            } else if hour >= hours.from {
                // Evening part: today owns it.
            } else if hour < hours.to {
                owner = (owner + 6) % 7
            } else {
                return false
            }
        }
        return days?.contains(owner) ?? true
    }
}
