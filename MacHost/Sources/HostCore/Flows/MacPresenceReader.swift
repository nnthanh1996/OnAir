import CoreGraphics
import Foundation
import OnAirFlow

/// How the Mac's login session is read. A protocol so tests can say "locked" or "idle for 9 min".
public protocol MacPresenceProbe: Sendable {
    /// Nil when the session can't be read at all.
    func isScreenLocked() -> Bool?
    /// Seconds since the last keyboard or mouse input.
    func idleSeconds() -> Double
}

/// The real thing: CoreGraphics session state.
public struct SystemMacPresenceProbe: MacPresenceProbe {
    public init() {}

    public func isScreenLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    public func idleSeconds() -> Double {
        // ~0 is kCGAnyInputEventType: the latest of any keyboard, mouse or tablet event.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// Reads the Mac's presence once, when asked. Unknown stays nil so a rule never acts on a guess.
public struct MacPresenceReader: Sendable {
    private let probe: any MacPresenceProbe

    public init(probe: any MacPresenceProbe = SystemMacPresenceProbe()) { self.probe = probe }

    public func read() -> MacPresence? {
        guard let locked = probe.isScreenLocked() else { return nil }
        return locked ? .locked : .active(idleSeconds: probe.idleSeconds())
    }
}
