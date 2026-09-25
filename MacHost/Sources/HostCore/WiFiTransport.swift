import Foundation
import Network
import WatchClawKit

/// Mac side of the Wi‑Fi link: WebSocket over TLS 1.3, full duplex. Session logic lives in
/// `SessionRouter`; this adapter only moves whole Frames on and off WebSocket connections.
@MainActor
public final class WiFiTransport {
    public static let defaultPort: UInt16 = 47_823

    private final class Channel: FrameChannel {
        let kind = LinkKind.wifi
        let connection: NWConnection
        init(_ connection: NWConnection) { self.connection = connection }

        func send(_ data: Data, then: (@Sendable () -> Void)?) {
            let context = NWConnection.ContentContext(
                identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)]
            )
            connection.send(content: data, contentContext: context, isComplete: true,
                            completion: .contentProcessed { _ in then?() })
        }

        func close() {
            connection.cancel()
        }
    }

    private let router: SessionRouter
    private let identity: Identity
    private let requestedPort: UInt16
    private var listener: NWListener?

    public init(router: SessionRouter, identity: Identity, port: UInt16 = defaultPort) {
        self.router = router
        self.identity = identity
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
        // If the system invalidates the listener later (e.g. network changes across sleep),
        // start a fresh one so watches can reconnect.
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            Task { @MainActor in await self?.restartListener() }
        }
        return listener.port?.rawValue ?? requestedPort
    }

    public func stop() {
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
    }

    private func restartListener() async {
        stop()
        for attempt in 1...10 {
            try? await Task.sleep(for: .seconds(min(attempt * 2, 10)))
            if (try? await start()) != nil { return }
        }
    }

    private func accept(_ connection: NWConnection) {
        let channel = Channel(connection)
        let session = router.open(channel)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: Task { @MainActor in self?.router.closed(session) }
            default: break
            }
        }
        connection.start(queue: .main)
        receive(on: channel, session: session)
    }

    private func receive(on channel: Channel, session: SessionRouter.Session) {
        channel.connection.receiveMessage { [weak self] data, context, _, error in
            // Control frames (ping/pong/close) are delivered here too; only data frames are ours.
            let opcode = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata)?.opcode
            Task { @MainActor in
                guard let self else { return }
                guard error == nil, opcode != .close else { return channel.close() }
                switch opcode {
                case .binary, .text:
                    if let data { await self.router.receive(data, from: session) }
                case .ping:
                    Self.pong(data, on: channel.connection)
                default:
                    break
                }
                self.receive(on: channel, session: session)
            }
        }
    }

    private static func pong(_ payload: Data?, on connection: NWConnection) {
        let context = NWConnection.ContentContext(
            identifier: "pong", metadata: [NWProtocolWebSocket.Metadata(opcode: .pong)]
        )
        connection.send(content: payload, contentContext: context, isComplete: true, completion: .idempotent)
    }
}
