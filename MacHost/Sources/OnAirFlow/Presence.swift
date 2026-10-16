import Foundation

/// What the Mac's login session is doing, as the host read it when an event arrived.
public enum MacPresence: Equatable, Sendable {
    case locked
    /// Unlocked; seconds since the last keyboard or mouse input.
    case active(idleSeconds: Double)
}

/// What a Mac is block means. Engine, captions and the editor all read it, so the rules live here once.
public struct MacCondition: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case active, idle, locked }
    public static let defaultMinutes = 5
    public static let minutesRange = 1...120

    public let state: State
    public let minutes: Int

    /// Nil when the settings are not valid: a missing or unknown state, or minutes outside 1…120.
    public init?(_ node: Node) {
        guard let raw = node.choice("state"), let state = State(rawValue: raw) else { return nil }
        let minutes = node.int("minutes") ?? Self.defaultMinutes
        guard Self.minutesRange.contains(minutes) else { return nil }
        self.state = state
        self.minutes = minutes
    }

    /// Unknown (nil) never matches. A locked Mac is neither idle nor active.
    public func matches(_ mac: MacPresence?) -> Bool {
        guard let mac else { return false }
        switch (state, mac) {
        case (.locked, .locked): return true
        case (.active, .active(let seconds)): return seconds < Double(minutes * 60)
        case (.idle, .active(let seconds)): return seconds >= Double(minutes * 60)
        default: return false
        }
    }

    public var caption: String {
        switch state {
        case .locked: "Mac locked"
        case .idle: "Mac idle \(minutes) min"
        case .active: "Mac active in last \(minutes) min"
        }
    }
}

/// What a Watch is block means.
public struct WatchCondition: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case connected, away }

    public let state: State

    public init?(_ node: Node) {
        guard let raw = node.choice("state"), let state = State(rawValue: raw) else { return nil }
        self.state = state
    }

    /// Unknown (nil) never matches, so "away" is never guessed.
    public func matches(_ connected: Bool?) -> Bool {
        guard let connected else { return false }
        return state == .connected ? connected : !connected
    }

    public var caption: String { state == .connected ? "Watch connected" : "Watch away" }
}
