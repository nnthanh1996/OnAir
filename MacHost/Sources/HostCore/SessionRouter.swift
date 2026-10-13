import CryptoKit
import Foundation
import Observation
import OnAirKit

/// One device connection as a transport sees it: a pipe for whole encoded Frames.
@MainActor
public protocol FrameChannel: AnyObject, Sendable {
    /// Which link carries this channel, for showing how a device is connected.
    var kind: LinkKind { get }
    /// Sends one encoded Frame; `then` runs once it has been handed to the transport.
    func send(_ data: Data, then: (@Sendable () -> Void)?)
    func close()
}

/// Everything about device sessions that doesn't depend on the transport: authentication,
/// pairing, dispatching device messages (checked against `RolePolicy`) to the PromptHub, and pushing prompts to devices.
/// Wi‑Fi and Bluetooth feed it Frames through `FrameChannel`s.
///
/// Every session must authenticate with its first frame: either a `register` signed by the
/// key it registers (plus a valid pairing token and the user's approval), or any frame signed
/// by an already-paired device. Frames the Mac sends are signed with its identity key.
@MainActor @Observable
public final class SessionRouter {
    @MainActor public final class Session: Sendable {
        fileprivate let channel: FrameChannel
        fileprivate var deviceKeyId: String?
        fileprivate var registering = false
        fileprivate var isOpen = true
        fileprivate init(_ channel: FrameChannel) { self.channel = channel }
    }

    /// Paired devices with an authenticated session right now, and the link each uses.
    public private(set) var connected: [String: LinkKind] = [:]
    /// When each device last connected, changed link or dropped, since OnAir started.
    public private(set) var lastSeen: [String: Date] = [:]

    @ObservationIgnored private let identity: Identity
    @ObservationIgnored private let hub: PromptHub
    @ObservationIgnored private let activity: AgentActivity
    @ObservationIgnored private let registry: DeviceRegistry
    @ObservationIgnored private let pairing: Pairing
    @ObservationIgnored private var sessions: [ObjectIdentifier: Session] = [:]
    @ObservationIgnored private var replay = ReplayGuard()
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var activityEvents: Task<Void, Never>?
    /// Plans and runs spoken requests from watches and iPhones; nil means voice is unavailable.
    @ObservationIgnored public var voiceDesk: VoiceDesk?

    /// Returns the current `.feed` snapshot for a phone's `sync`; nil means no feed yet.
    @ObservationIgnored public var feedProvider: (@MainActor () -> Message)?
    /// A phone rated a feed item.
    @ObservationIgnored public var onFeedback: (@MainActor (_ itemId: String, _ signal: FeedSignal) -> Void)?

    public init(
        identity: Identity, hub: PromptHub, activity: AgentActivity = AgentActivity(),
        registry: DeviceRegistry, pairing: Pairing
    ) {
        self.identity = identity
        self.hub = hub
        self.activity = activity
        self.registry = registry
        self.pairing = pairing
    }

    /// Starts pushing prompt and agent-activity changes to authenticated devices.
    public func start() {
        guard events == nil else { return }
        let activityStream = activity.changes()
        activityEvents = Task { [weak self] in
            for await working in activityStream {
                guard let self else { return }
                broadcast(.activity(working: working, app: activity.app))
            }
        }
        let stream = hub.events()
        events = Task { [weak self] in
            for await event in stream {
                switch event {
                case .posted(let prompt), .realert(let prompt): self?.broadcast(.prompt(prompt))
                case .closed(let id, let reason): self?.broadcast(.promptClosed(id: id, reason: reason))
                }
            }
        }
    }

    public func stop() {
        events?.cancel()
        events = nil
        activityEvents?.cancel()
        activityEvents = nil
        for session in sessions.values { session.channel.close() }
        sessions.removeAll()
        refreshConnected()
    }

    /// Unpairs a device and drops its live sessions on every transport.
    public func revoke(_ keyId: String) throws {
        try registry.remove(keyId)
        for session in sessions.values where session.deviceKeyId == keyId {
            session.channel.close()
        }
    }

    private func refreshConnected() {
        var now: [String: LinkKind] = [:]
        for session in sessions.values where session.isOpen {
            if let keyId = session.deviceKeyId { now[keyId] = session.channel.kind }
        }
        if now != connected {
            lastSeen = ConnectionSummary.updatedLastSeen(lastSeen, before: connected, after: now, now: .now)
            connected = now
        }
    }

    /// Whether the device has an authenticated session right now (so it sees prompts live).
    public func isConnected(_ keyId: String) -> Bool {
        sessions.values.contains { $0.isOpen && $0.deviceKeyId == keyId }
    }

    // MARK: Transport entry points

    /// A transport accepted a new connection. It has 10 s to present a valid first frame.
    public func open(_ channel: FrameChannel) -> Session {
        let session = Session(channel)
        sessions[ObjectIdentifier(session)] = session
        Task { [weak session] in
            try? await Task.sleep(for: .seconds(10))
            if let session, session.isOpen, session.deviceKeyId == nil, !session.registering {
                session.channel.close()
            }
        }
        return session
    }

    /// The transport's connection ended.
    public func closed(_ session: Session) {
        session.isOpen = false
        sessions[ObjectIdentifier(session)] = nil
        refreshConnected()
    }

    /// One complete encoded Frame arrived on `session`.
    public func receive(_ data: Data, from session: Session) async {
        guard session.isOpen else { return }
        guard let frame = try? Frame.decode(data) else { return close(session, code: "malformed") }

        if session.deviceKeyId == nil, let (envelope, key) = try? frame.openRegistration() {
            guard (try? replay.check(envelope)) != nil else { return close(session, code: "replay") }
            return await register(envelope, key: key, session: session)
        }

        guard let envelope = try? frame.open(keyLookup: { [registry] in registry.key(for: $0) }),
              session.deviceKeyId == nil || session.deviceKeyId == frame.keyId
        else { return close(session, code: "unauthenticated") }
        do {
            try replay.check(envelope)
        } catch {
            return send(.error(code: "replay", message: "Stale or repeated frame"), to: session)
        }
        session.deviceKeyId = frame.keyId
        refreshConnected()

        // Who may send what is decided in one place, before any message is handled.
        let role = registry.role(for: frame.keyId)
        switch RolePolicy.check(envelope.message, from: role) {
        case .allowed: break
        case .wrongRole: return send(.error(code: "wrong_role", message: "Not allowed for this device"), to: session)
        case .unexpected: return send(.error(code: "unexpected", message: "Unexpected message"), to: session)
        }

        switch envelope.message {
        case .sync:
            if role == .phone {
                if let feed = feedProvider?() { send(feed, to: session) }
                return
            }
            for prompt in hub.pending { send(.prompt(prompt), to: session) }
            send(.activity(working: activity.isWorking, app: activity.app), to: session)
        case .choose(let promptId, let optionId):
            do {
                // `RolePolicy` admits `.choose` from watches only, so this is the watch's own answer.
                let option = try hub.answer(promptId: promptId, optionId: optionId, fromWatch: true)
                send(.result(ok: true, message: option.label), to: session)
            } catch {
                send(.error(code: "\(error)", message: "Answer not accepted"), to: session)
            }
        case .unpair:
            try? revoke(frame.keyId)
        case .feedback(let itemId, let signal):
            onFeedback?(itemId, signal)
        case .watchCodeRequest:
            let info = pairing.begin()
            send(.watchCode(token: info.token, expiresAt: info.expiresAt), to: session)
        case .pushToken(let token):
            // APNs tokens are 32 bytes today; allow headroom but refuse junk.
            guard (8...256).contains(token.count) else {
                return send(.error(code: "pushToken", message: "Invalid push token"), to: session)
            }
            try? registry.setPushToken(token, for: frame.keyId)
        case .ask(let askId, let text):
            guard let caller = voiceCaller(frame.keyId, role) else { return }
            guard let voiceDesk else {
                return send(.error(code: "unsupported", message: "Voice requests are not set up on this Mac"), to: session)
            }
            let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...500).contains(request.count) else {
                return send(.error(code: "ask", message: "Say a request of up to 500 characters"), to: session)
            }
            send(.thinking(askId: askId), to: session)
            // The model can take a while; keep handling this session's frames meanwhile.
            Task { answer(askId, with: await voiceDesk.ask(request, id: askId, from: caller), on: session) }
        case .confirm(let askId, let approve):
            // Bound to the device (VoiceDesk checks the caller), not to this connection: a link
            // replaced while Siri asked "Approve?" still delivers the answer.
            guard let caller = voiceCaller(frame.keyId, role) else { return }
            // Unknown or expired gets a reply the device matches by askId, so it never assumes approval.
            let unknown = VoiceReply(speech: VoiceLines.expired)
            guard let voiceDesk else { return answer(askId, with: unknown, on: session) }
            Task {
                let reply = await voiceDesk.confirm(askId: askId, approve: approve, from: caller,
                                                    within: VoiceTurn.Budgets.relayed.final)
                answer(askId, with: reply ?? unknown, on: session)
            }
        case .register, .registered, .prompt, .promptClosed, .thinking, .answer, .activity, .result,
             .error, .feed, .watchCode:
            return // RolePolicy answered these `unexpected` above.
        }
    }

    // MARK: Internals

    /// Who is speaking, by the device's role. RolePolicy has already refused a key with no role.
    private func voiceCaller(_ keyId: String, _ role: DeviceRole?) -> VoiceCaller? {
        switch role {
        case .watch: .watch(keyId: keyId)
        case .phone: .phone(keyId: keyId)
        case nil: nil
        }
    }

    /// Sends a voice reply to the session that asked (or confirmed).
    private func answer(_ askId: UUID, with reply: VoiceReply, on session: Session) {
        if session.isOpen { send(.answer(askId: askId, reply: reply), to: session) }
    }

    private func register(_ envelope: Envelope, key: P256.Signing.PublicKey, session: Session) async {
        guard case .register(_, let rawName, let token, let apnsToken, let claimedRole) = envelope.message else { return }
        let role = claimedRole ?? .legacyDefault
        // Checked before the token so a second device doesn't burn the first one's pairing window.
        guard pairing.awaitingApproval == nil else {
            return close(session, code: "pairing_busy", message: "Another device is waiting for approval")
        }
        guard pairing.consume(token) else { return close(session, code: "pairing", message: "Pairing code invalid or expired") }
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))

        session.registering = true
        let approved = await pairing.requestApproval(deviceName: name.isEmpty ? "Unnamed device" : name, role: role)
        session.registering = false
        guard approved, session.isOpen else {
            return close(session, code: "denied", message: "Pairing was not approved on the Mac")
        }
        do {
            // Only roles that are woken by push keep a token (pushes use the watch's APNs topic).
            try registry.add(publicKey: key, name: name,
                             apnsToken: RolePolicy.receivesPush(role) ? apnsToken : nil, role: role)
        } catch {
            return close(session, code: "storage", message: "Could not save the device")
        }
        session.deviceKeyId = key.keyId
        refreshConnected()
        send(.registered, to: session)
    }

    /// Sends a feed message to every connected phone (never to watches).
    public func publishFeed(_ message: Message) { broadcast(message) }

    /// Sends `message` to every authenticated session whose device has the role
    /// `RolePolicy.audience(of:)` names for it.
    private func broadcast(_ message: Message) {
        guard let role = RolePolicy.audience(of: message) else {
            return assertionFailure("\(message) is not a broadcast")
        }
        for session in sessions.values {
            guard let keyId = session.deviceKeyId else { continue }
            guard let deviceRole = registry.role(for: keyId) else {
                session.channel.close() // revoked since it connected
                continue
            }
            guard deviceRole == role else { continue }
            send(message, to: session)
        }
    }

    private func send(_ message: Message, to session: Session, then: (@Sendable () -> Void)? = nil) {
        guard let data = try? identity.seal(message).encoded() else { return }
        session.channel.send(data, then: then)
    }

    private func close(_ session: Session, code: String, message: String = "Connection refused") {
        let channel = session.channel
        session.isOpen = false
        send(.error(code: code, message: message), to: session) { Task { @MainActor in channel.close() } }
    }
}
