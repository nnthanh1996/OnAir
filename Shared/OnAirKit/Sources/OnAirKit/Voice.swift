import Foundation

/// Something a device does itself after a spoken request, because it owns that state.
public enum DeviceDirective: Codable, Sendable, Equatable {
    /// iPhone: switch to the theme with this spoken name.
    case setTheme(name: String)
    /// iPhone: ask the watch to reconnect to the Mac.
    case reconnectWatch
}

/// The Mac's answer to one spoken request: what Siri says, and what happens next.
public struct VoiceReply: Codable, Sendable, Equatable {
    public enum Next: Codable, Sendable, Equatable {
        /// Siri says `speech` and the turn ends.
        case done
        /// Siri asks `speech` ("Open Notes?"), and the device sends `.confirm` with the answer.
        case confirm
        /// High risk: the question waits on the watch. The id is set only when the watch asked,
        /// so the watch can bring that question to the front.
        case approveOnWatch(promptId: UUID?)
        /// The device does this, then Siri says `speech`.
        case directive(DeviceDirective)
    }

    public var speech: String
    public var next: Next

    public init(speech: String, next: Next = .done) {
        self.speech = speech
        self.next = next
    }
}

/// What Siri says when the device answers by itself, or when the Mac's answer never came.
public enum VoiceLines {
    public static let notPaired = "OnAir isn't paired with a Mac yet. Pair it from the iPhone app."
    public static let unreachable = "I couldn't reach your Mac. Check it's awake and OnAir is running."
    public static let stillThinking = "Your Mac is still thinking. The answer will show in OnAir."
    public static let stillRunning = "Approved. Your Mac is still running it."
    /// The answer to "Approve?" never left the device, so the question is still waiting.
    public static let notDelivered = "I couldn't reach your Mac. Answer it on your watch."
    /// "Yes" was sent but no reply came: only the Mac may say "Approved".
    public static let noAnswer = "Your Mac didn't answer. Check OnAir to see if it went through."
    public static let cancelled = "Cancelled."
    public static let alreadyAnswered = "That was already answered."
    public static let expired = "That request expired."
    public static let reconnecting = "Reconnecting your watch."
    public static let watchAlreadyConnected = "Your watch is already connected."
    public static let unclear = "I didn't catch that."
    public static let openToApprove = "Open OnAir to approve it."
    public static let doFromPhone = "Do that from your iPhone."

    public static func switched(to theme: String) -> String { "Switched to \(theme)." }
    public static func noTheme(_ name: String) -> String { "I couldn't find a theme called \(name)." }
}
