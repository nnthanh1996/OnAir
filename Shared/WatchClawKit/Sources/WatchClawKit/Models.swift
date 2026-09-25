import Foundation

public enum Risk: String, Codable, Sendable, Comparable {
    case low, medium, high

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    public static func < (lhs: Risk, rhs: Risk) -> Bool { lhs.rank < rhs.rank }
}

public struct Option: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// A question with options, flowing Mac → watch. Agent proposals, terminal
/// `watchclaw ask` calls and OpenClaw exec-approvals all become a Prompt.
public struct Prompt: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    /// Who asked: "agent", "cli", "openclaw", …
    public let source: String
    public let title: String
    public let body: String?
    public let options: [Option]
    public let risk: Risk
    public let expiresAt: Date

    public init(
        id: UUID = UUID(), source: String, title: String, body: String? = nil,
        options: [Option], risk: Risk = .low, expiresAt: Date
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.body = body
        self.options = options
        self.risk = risk
        self.expiresAt = expiresAt
    }
}

public enum CloseReason: String, Codable, Sendable {
    case answered, expired, cancelled
}

/// Every message either side can send. Either side may send at any time (full duplex).
public enum Message: Codable, Sendable, Equatable {
    // Watch → Mac
    case register(publicKey: Data, deviceName: String, pairingToken: String, apnsToken: Data?)
    case ask(id: UUID, text: String)
    case choose(promptId: UUID, optionId: String)
    case sync
    /// The device's current APNs token (it can change, and usually arrives after pairing).
    case pushToken(Data)

    // Mac → Watch
    case registered
    case prompt(Prompt)
    case promptClosed(id: UUID, reason: CloseReason)
    case thinking(askId: UUID)
    case result(ok: Bool, message: String)
    case error(code: String, message: String)
}
