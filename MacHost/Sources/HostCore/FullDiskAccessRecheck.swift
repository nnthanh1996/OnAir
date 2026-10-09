import Foundation

/// When to check Full Disk Access again. The check opens (and so copies) the notification
/// database, so it isn't repeated every time OnAir becomes active: only when the user may have
/// changed it in System Settings, or the last check is old.
public struct FullDiskAccessRecheck: Sendable {
    public enum Trigger: Sendable {
        /// Preferences appeared, the user asked to refresh, or a permission was just requested.
        case explicit
        /// OnAir became the active app again.
        case activated
    }

    /// How old a check may get before becoming active checks again anyway.
    public static let maxAge: Duration = .seconds(300)

    private var lastCheck: ContinuousClock.Instant?
    private var sentToSettings = false

    public init() {}

    /// System Settings was opened, where the user may grant or revoke it.
    public mutating func openedSettings() {
        sentToSettings = true
    }

    /// Whether to check now; when it says yes, the check counts as done at `now`.
    public mutating func shouldCheck(_ trigger: Trigger, now: ContinuousClock.Instant = .now) -> Bool {
        let due = switch trigger {
        case .explicit: true
        case .activated: sentToSettings || lastCheck.map { now - $0 >= Self.maxAge } ?? true
        }
        if due {
            lastCheck = now
            sentToSettings = false
        }
        return due
    }
}
