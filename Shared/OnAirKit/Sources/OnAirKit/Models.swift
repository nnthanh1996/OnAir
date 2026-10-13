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

/// The Mac app a request came from (Claude, Terminal, VS Code, …), so the watch can show it.
public struct SourceApp: Codable, Sendable, Hashable {
    public let name: String
    /// The app's icon as a small PNG.
    public let icon: Data?

    public init(name: String, icon: Data?) {
        self.name = name
        self.icon = icon
    }
}

/// A question with options, flowing Mac → watch. Agent proposals, terminal
/// `onair ask` calls and OpenClaw exec-approvals all become a Prompt.
public struct Prompt: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    /// Who asked: "agent", "cli", "openclaw", …
    public let source: String
    public let title: String
    public let body: String?
    public let options: [Option]
    public let risk: Risk
    public let expiresAt: Date
    /// The app that asked, when the Mac could tell.
    public let app: SourceApp?
    /// How many times the Mac has re-alerted this prompt (remind later, escalate); nil for the
    /// original. A watch that already shows the prompt alerts again when this goes up. Optional,
    /// so frames from older Macs and to older watches still decode.
    public var repeatNo: Int?

    public init(
        id: UUID = UUID(), source: String, title: String, body: String? = nil,
        options: [Option], risk: Risk = .low, expiresAt: Date, app: SourceApp? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.body = body
        self.options = options
        self.risk = risk
        self.expiresAt = expiresAt
        self.app = app
    }
}

public enum CloseReason: String, Codable, Sendable {
    case answered, expired, cancelled
}

/// Every message either side can send. Either side may send at any time (full duplex).
/// Which device role may send which message, and who a Mac broadcast reaches, is decided in one
/// place: `RolePolicy` in HostCore. The comments on the cases are a reading aid, not the rules.
public enum Message: Codable, Sendable, Equatable {
    // Device → Mac (watch or iPhone; `RolePolicy` says which role may send each)
    case register(publicKey: Data, deviceName: String, pairingToken: String, apnsToken: Data?, role: DeviceRole?)
    case ask(id: UUID, text: String)
    /// The user's answer to a Siri "Approve?" for one of this session's own asks.
    case confirm(askId: UUID, approve: Bool)
    /// Watch only: the answer to a prompt.
    case choose(promptId: UUID, optionId: String)
    case sync
    /// Watch only: the device's current APNs token (it can change, and usually arrives after pairing).
    case pushToken(Data)
    /// The user unpaired this device: the Mac forgets it and closes the session.
    case unpair
    /// Phone → Mac: feedback on a feed item.
    case feedback(itemId: String, signal: FeedSignal)
    /// Phone → Mac: "give me a one-time code so my watch can pair".
    case watchCodeRequest

    // Mac → device (prompts, closes and activity go to the watch; the feed goes to the phone)
    case registered
    case prompt(Prompt)
    case promptClosed(id: UUID, reason: CloseReason)
    case thinking(askId: UUID)
    /// The Mac's reply to `.ask` or `.confirm`, sent only to the session that asked.
    case answer(askId: UUID, reply: VoiceReply)
    /// Whether any agent on the Mac is busy, and in which app. Sent on change and in reply to `sync`.
    case activity(working: Bool, app: SourceApp?)
    case result(ok: Bool, message: String)
    case error(code: String, message: String)

    // Mac → Phone
    /// The whole feed, highest priority first (a full snapshot, at most 50 items).
    case feed(version: Int, items: [FeedItem])
    case watchCode(token: String, expiresAt: Date)
}

extension Message {
    /// The role a `register` declares; devices that predate roles are watches.
    public var registerRole: DeviceRole? {
        guard case .register(_, _, _, _, let role) = self else { return nil }
        return role ?? .legacyDefault
    }
}
