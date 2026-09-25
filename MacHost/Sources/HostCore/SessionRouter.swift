import CryptoKit
import Foundation
import WatchClawKit

/// One device connection as a transport sees it: a pipe for whole encoded Frames.
@MainActor
public protocol FrameChannel: AnyObject, Sendable {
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
@MainActor
public final class SessionRouter {
    @MainActor public final class Session: Sendable {
        fileprivate let channel: FrameChannel
        fileprivate var deviceKeyId: String?
        fileprivate var registering = false
        fileprivate var isOpen = true
        fileprivate init(_ channel: FrameChannel) { self.channel = channel }
    }

    private let identity: Identity
    private let hub: PromptHub
    private let activity: AgentActivity
    private let registry: DeviceRegistry
    private let pairing: Pairing
    private var sessions: [ObjectIdentifier: Session] = [:]
    private var replay = ReplayGuard()
    private var events: Task<Void, Never>?
    private var activityEvents: Task<Void, Never>?
    /// Handles a device's voice request (`ask`); nil means voice requests are unavailable.
    public var askHandler: (@MainActor (String) async -> (ok: Bool, message: String))?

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
                case .posted(let prompt): self?.broadcast(.prompt(prompt))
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
    }

    /// Unpairs a device and drops its live sessions on every transport.
    public func revoke(_ keyId: String) throws {
        try registry.remove(keyId)
        for session in sessions.values where session.deviceKeyId == keyId {
            session.channel.close()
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

        switch envelope.message {
        case .sync:
            for prompt in hub.pending { send(.prompt(prompt), to: session) }
            send(.activity(working: activity.isWorking, app: activity.app), to: session)
        case .choose(let promptId, let optionId):
            do {
                let option = try hub.answer(promptId: promptId, optionId: optionId)
                send(.result(ok: true, message: option.label), to: session)
            } catch {
                send(.error(code: "\(error)", message: "Answer not accepted"), to: session)
            }
        case .pushToken(let token):
            // APNs tokens are 32 bytes today; allow headroom but refuse junk.
            guard (8...256).contains(token.count) else {
                return send(.error(code: "pushToken", message: "Invalid push token"), to: session)
            }
            try? registry.setPushToken(token, for: frame.keyId)
        case .ask(let askId, let text):
            let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let askHandler else {
                return send(.error(code: "unsupported", message: "Voice requests are not set up on this Mac"), to: session)
            }
            guard (1...500).contains(request.count) else {
                return send(.error(code: "ask", message: "Say a request of up to 500 characters"), to: session)
            }
            send(.thinking(askId: askId), to: session)
            // Can take a while (model, then waiting for approval); keep handling this session's frames meanwhile.
            Task {
                let outcome = await askHandler(request)
                if session.isOpen { send(.result(ok: outcome.ok, message: outcome.message), to: session) }
            }
        default:
            send(.error(code: "unexpected", message: "Unexpected message"), to: session)
        }
    }

    // MARK: Internals

    private func register(_ envelope: Envelope, key: P256.Signing.PublicKey, session: Session) async {
        guard case .register(_, let rawName, let token, let apnsToken) = envelope.message else { return }
        guard pairing.consume(token) else { return close(session, code: "pairing", message: "Pairing code invalid or expired") }
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))

        session.registering = true
        let approved = await pairing.requestApproval(deviceName: name.isEmpty ? "Unnamed device" : name)
        session.registering = false
        guard approved, session.isOpen else {
            return close(session, code: "denied", message: "Pairing was not approved on the Mac")
        }
        do {
            try registry.add(publicKey: key, name: name, apnsToken: apnsToken)
        } catch {
            return close(session, code: "storage", message: "Could not save the device")
        }
        session.deviceKeyId = key.keyId
        send(.registered, to: session)
    }

    private func broadcast(_ message: Message) {
        for session in sessions.values {
            guard let keyId = session.deviceKeyId else { continue }
            guard registry.key(for: keyId) != nil else {
                session.channel.close() // revoked since it connected
                continue
            }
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
