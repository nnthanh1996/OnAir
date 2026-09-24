import CryptoKit
import Foundation
import Network
import WatchClawKit

/// Mac side of the Wi‑Fi link: WebSocket over TLS 1.3, full duplex.
///
/// Every connection must authenticate with its first frame: either a `register` signed by
/// the key it registers (plus a valid pairing token and the user's approval), or any frame
/// signed by an already-paired device. Frames the Mac sends are signed with its identity key.
@MainActor
public final class WiFiTransport {
    public static let defaultPort: UInt16 = 47_823

    @MainActor private final class Session {
        let connection: NWConnection
        var deviceKeyId: String?
        var registering = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private let identity: Identity
    private let hub: PromptHub
    private let registry: DeviceRegistry
    private let pairing: Pairing
    private let requestedPort: UInt16
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: Session] = [:]
    private var replay = ReplayGuard()
    private var events: Task<Void, Never>?

    public init(identity: Identity, hub: PromptHub, registry: DeviceRegistry, pairing: Pairing, port: UInt16 = defaultPort) {
        self.identity = identity
        self.hub = hub
        self.registry = registry
        self.pairing = pairing
        self.requestedPort = port
    }

    /// Starts listening and returns the bound port (pass port 0 to get any free port).
    @discardableResult
    public func start() async throws -> UInt16 {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try identity.tlsIdentity())
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let params = NWParameters(tls: tls)
        let websocket = NWProtocolWebSocket.Options()
        // Pings are answered in `receive` (auto-reply doesn't fire while we consume messages).
        websocket.maximumMessageSize = BLEFraming.maxFrameSize
        params.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)

        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .main)
        }
        self.listener = listener

        let stream = hub.events()
        events = Task { [weak self] in
            for await event in stream {
                switch event {
                case .posted(let prompt): self?.broadcast(.prompt(prompt))
                case .closed(let id, let reason): self?.broadcast(.promptClosed(id: id, reason: reason))
                }
            }
        }
        return listener.port?.rawValue ?? requestedPort
    }

    public func stop() {
        events?.cancel()
        listener?.cancel()
        for session in sessions.values { session.connection.cancel() }
        sessions.removeAll()
    }

    /// Unpairs a device and drops its live connections.
    public func revoke(_ keyId: String) throws {
        try registry.remove(keyId)
        for session in sessions.values where session.deviceKeyId == keyId {
            session.connection.cancel()
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let session = Session(connection)
        let id = ObjectIdentifier(session)
        sessions[id] = session
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { @MainActor in self?.sessions[id] = nil }
            default: break
            }
        }
        connection.start(queue: .main)
        receive(session)
        // An unauthenticated connection gets 10 s to present a valid first frame.
        Task { [weak session] in
            try? await Task.sleep(for: .seconds(10))
            if let session, session.deviceKeyId == nil, !session.registering { session.connection.cancel() }
        }
    }

    private func receive(_ session: Session) {
        session.connection.receiveMessage { [weak self] data, context, _, error in
            // Control frames (ping/pong/close) are delivered here too; only data frames are ours.
            let opcode = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata)?.opcode
            Task { @MainActor in
                guard let self else { return }
                guard error == nil, opcode != .close else { return session.connection.cancel() }
                switch opcode {
                case .binary, .text:
                    if let data { await self.handle(data, from: session) }
                case .ping:
                    self.pong(data, to: session)
                default:
                    break
                }
                self.receive(session)
            }
        }
    }

    private func handle(_ data: Data, from session: Session) async {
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
        case .choose(let promptId, let optionId):
            do {
                let option = try hub.answer(promptId: promptId, optionId: optionId)
                send(.result(ok: true, message: option.label), to: session)
            } catch {
                send(.error(code: "\(error)", message: "Answer not accepted"), to: session)
            }
        case .ask:
            send(.error(code: "unsupported", message: "Voice requests are not available yet"), to: session)
        default:
            send(.error(code: "unexpected", message: "Unexpected message"), to: session)
        }
    }

    private func register(_ envelope: Envelope, key: P256.Signing.PublicKey, session: Session) async {
        guard case .register(_, let rawName, let token, let apnsToken) = envelope.message else { return }
        guard pairing.consume(token) else { return close(session, code: "pairing", message: "Pairing code invalid or expired") }
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))

        session.registering = true
        let approved = await pairing.requestApproval(deviceName: name.isEmpty ? "Unnamed device" : name)
        session.registering = false
        guard approved, sessions[ObjectIdentifier(session)] != nil else {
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

    // MARK: Sending

    private func broadcast(_ message: Message) {
        for session in sessions.values {
            guard let keyId = session.deviceKeyId else { continue }
            guard registry.key(for: keyId) != nil else {
                session.connection.cancel() // revoked since it connected
                continue
            }
            send(message, to: session)
        }
    }

    private func send(_ message: Message, to session: Session, then: (@Sendable () -> Void)? = nil) {
        guard let data = try? identity.seal(message).encoded() else { return }
        let context = NWConnection.ContentContext(
            identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]
        )
        session.connection.send(content: data, contentContext: context, isComplete: true,
                                completion: .contentProcessed { _ in then?() })
    }

    private func pong(_ payload: Data?, to session: Session) {
        let context = NWConnection.ContentContext(
            identifier: "pong", metadata: [NWProtocolWebSocket.Metadata(opcode: .pong)]
        )
        session.connection.send(content: payload, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func close(_ session: Session, code: String, message: String = "Connection refused") {
        let connection = session.connection
        send(.error(code: code, message: message), to: session) { connection.cancel() }
    }
}
