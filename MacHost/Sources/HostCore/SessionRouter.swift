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
/// pairing, dispatching watch messages to the PromptHub, and pushing prompts to devices.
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
        /// Voice requests this session asked whose reply may still need a `.confirm`.
        fileprivate var asks: Set<UUID> = []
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
                broadcast(.activity(working: working, app: activity.app), to: .watch)
            }
        }
        let stream = hub.events()
        events = Task { [weak self] in
            for await event in stream {
                switch event {
                case .posted(let prompt): self?.broadcast(.prompt(prompt), to: .watch)
                case .closed(let id, let reason): self?.broadcast(.promptClosed(id: id, reason: reason), to: .watch)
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

        switch envelope.message {
        case .sync:
            if registry.role(for: frame.keyId) == .phone {
                if let feed = feedProvider?() { send(feed, to: session) }
                return
            }
            for prompt in hub.pending { send(.prompt(prompt), to: session) }
            send(.activity(working: activity.isWorking, app: activity.app), to: session)
        case .choose(let promptId, let optionId):
            guard requireRole(.watch, session) else { return }
            do {
                let option = try hub.answer(promptId: promptId, optionId: optionId)
                send(.result(ok: true, message: option.label), to: session)
            } catch {
                send(.error(code: "\(error)", message: "Answer not accepted"), to: session)
            }
        case .unpair:
            try? revoke(frame.keyId)
        case .feedback(let itemId, let signal):
            guard requireRole(.phone, session) else { return }
            onFeedback?(itemId, signal)
        case .watchCodeRequest:
            guard requireRole(.phone, session) else { return }
            let info = pairing.begin()
            send(.watchCode(token: info.token, expiresAt: info.expiresAt), to: session)
        case .pushToken(let token):
            guard requireRole(.watch, session) else { return }
            // APNs tokens are 32 bytes today; allow headroom but refuse junk.
            guard (8...256).contains(token.count) else {
                return send(.error(code: "pushToken", message: "Invalid push token"), to: session)
            }
            try? registry.setPushToken(token, for: frame.keyId)
        case .ask(let askId, let text):
            guard let caller = voiceCaller(frame.keyId, session) else { return }
            guard let voiceDesk else {
                return send(.error(code: "unsupported", message: "Voice requests are not set up on this Mac"), to: session)
            }
            let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...500).contains(request.count) else {
                return send(.error(code: "ask", message: "Say a request of up to 500 characters"), to: session)
            }
            send(.thinking(askId: askId), to: session)
            session.asks.insert(askId)
            // The model can take a while; keep handling this session's frames meanwhile.
            Task { answer(askId, with: await voiceDesk.ask(request, id: askId, from: caller), on: session) }
        case .confirm(let askId, let approve):
            guard let caller = voiceCaller(frame.keyId, session) else { return }
            guard let voiceDesk, session.asks.contains(askId) else {
                return send(.error(code: "confirm", message: "Unknown request"), to: session)
            }
            Task {
                guard let reply = await voiceDesk.confirm(askId: askId, approve: approve, from: caller) else {
                    session.asks.remove(askId)
                    if session.isOpen { send(.error(code: "confirm", message: "Unknown request"), to: session) }
                    return
                }
                answer(askId, with: reply, on: session)
            }
        default:
            send(.error(code: "unexpected", message: "Unexpected message"), to: session)
        }
    }

    // MARK: Internals

    /// Who is speaking, by the device's role; a key with no role was revoked.
    private func voiceCaller(_ keyId: String, _ session: Session) -> VoiceCaller? {
        switch registry.role(for: keyId) {
        case .watch: return .watch(keyId: keyId)
        case .phone: return .phone(keyId: keyId)
        case nil:
            send(.error(code: "wrong_role", message: "Not allowed for this device"), to: session)
            return nil
        }
    }

    /// Sends a voice reply to the device that asked. The askId stays open only while Siri asks "Approve?".
    private func answer(_ askId: UUID, with reply: VoiceReply, on session: Session) {
        if reply.next != .confirm { session.asks.remove(askId) }
        if session.isOpen { send(.answer(askId: askId, reply: reply), to: session) }
    }

    private func register(_ envelope: Envelope, key: P256.Signing.PublicKey, session: Session) async {
        guard case .register(_, let rawName, let token, let apnsToken, let role) = envelope.message else { return }
        // Checked before the token so a second device doesn't burn the first one's pairing window.
        guard pairing.awaitingApproval == nil else {
            return close(session, code: "pairing_busy", message: "Another device is waiting for approval")
        }
        guard pairing.consume(token) else { return close(session, code: "pairing", message: "Pairing code invalid or expired") }
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))

        session.registering = true
        let approved = await pairing.requestApproval(deviceName: name.isEmpty ? "Unnamed device" : name, role: role ?? .watch)
        session.registering = false
        guard approved, session.isOpen else {
            return close(session, code: "denied", message: "Pairing was not approved on the Mac")
        }
        do {
            try registry.add(publicKey: key, name: name, apnsToken: apnsToken, role: role ?? .watch)
        } catch {
            return close(session, code: "storage", message: "Could not save the device")
        }
        session.deviceKeyId = key.keyId
        refreshConnected()
        send(.registered, to: session)
    }

    /// Sends a feed message to every connected phone (never to watches).
    public func publishFeed(_ message: Message) { broadcast(message, to: .phone) }

    private func requireRole(_ role: DeviceRole, _ session: Session) -> Bool {
        guard let keyId = session.deviceKeyId, registry.role(for: keyId) == role else {
            send(.error(code: "wrong_role", message: "Not allowed for this device"), to: session)
            return false
        }
        return true
    }

    private func broadcast(_ message: Message, to role: DeviceRole) {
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
