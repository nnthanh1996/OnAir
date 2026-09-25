import CryptoKit
import Foundation
import Network
import Testing
import WatchClawKit
@testable import HostCore

/// A stand-in OpenClaw gateway (protocol v4 over plain WebSocket on loopback). It checks the
/// connect handshake the way the real gateway does, including the Ed25519 device signature
/// over the v2 payload, then lets a test push events and records requests.
@MainActor
final class FakeGateway {
    var expectedToken: String?
    private(set) var connectedDeviceId: String?
    private(set) var requests: [GatewayFrame] = []
    private var listener: NWListener?
    private var client: NWConnection?
    let nonce = UUID().uuidString
    let ts = Int64(Date.now.timeIntervalSince1970 * 1000)

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        let listener = try NWListener(using: params, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; continuation.resume()
                case .failed(let error): listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .main)
        }
        self.listener = listener
        return listener.port!.rawValue
    }

    func stop() {
        client?.cancel()
        listener?.cancel()
    }

    func push(event: String, payload: JSONValue) {
        send(GatewayFrame(type: "event", payload: payload, event: event))
    }

    private func accept(_ connection: NWConnection) {
        client = connection
        connection.start(queue: .main)
        push(event: "connect.challenge", payload: ["nonce": .string(nonce), "ts": .number(Double(ts))])
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, let data, error == nil,
                      let frame = try? JSONDecoder().decode(GatewayFrame.self, from: data) else { return }
                self.handle(frame)
                self.receive(on: connection)
            }
        }
    }

    private func handle(_ frame: GatewayFrame) {
        requests.append(frame)
        switch frame.method {
        case "connect":
            if let problem = verifyConnect(frame.params) {
                respond(to: frame, ok: false, error: ["code": "unauthorized", "message": .string(problem)])
            } else {
                respond(to: frame, ok: true, payload: ["type": "hello-ok", "protocol": 4])
            }
        case "exec.approval.resolve":
            respond(to: frame, ok: true, payload: ["ok": true])
        case "agent":
            respond(to: frame, ok: true, payload: ["runId": "run-1", "status": "accepted"])
        case "agent.wait":
            respond(to: frame, ok: true, payload: ["runId": "run-1", "status": "ok"])
        default:
            respond(to: frame, ok: false, error: ["message": "unknown method"])
        }
    }

    /// Mirrors the gateway's checks; returns why the connect is refused, if it is.
    private func verifyConnect(_ params: JSONValue?) -> String? {
        guard let params, params["minProtocol"]?.number == 4, params["role"]?.string == "operator",
              let scopes = params["scopes"]?.array?.compactMap(\.string), scopes.contains("operator.approvals"),
              let clientId = params["client"]?["id"]?.string, let mode = params["client"]?["mode"]?.string,
              let device = params["device"], let deviceId = device["id"]?.string,
              let keyData = device["publicKey"]?.string.flatMap(Data.init(base64URL:)),
              let signature = device["signature"]?.string.flatMap(Data.init(base64URL:)),
              device["nonce"]?.string == nonce, device["signedAt"]?.number == Double(ts),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else { return "malformed connect" }
        let token = params["auth"]?["token"]?.string
        if let expectedToken, token != expectedToken { return "gateway token mismatch" }
        guard SHA256.hash(data: keyData).map({ String(format: "%02x", $0) }).joined() == deviceId else {
            return "device id does not match key"
        }
        let payload = ["v2", deviceId, clientId, mode, "operator", scopes.joined(separator: ","),
                       String(ts), token ?? "", nonce].joined(separator: "|")
        guard key.isValidSignature(signature, for: Data(payload.utf8)) else { return "device signature invalid" }
        connectedDeviceId = deviceId
        return nil
    }

    private func respond(to frame: GatewayFrame, ok: Bool, payload: JSONValue? = nil, error: JSONValue? = nil) {
        send(GatewayFrame(type: "res", id: frame.id, ok: ok, payload: payload, error: error))
    }

    private func send(_ frame: GatewayFrame) {
        guard let client, let data = try? JSONEncoder().encode(frame) else { return }
        let context = NWConnection.ContentContext(identifier: "t", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        client.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }
}

@MainActor
final class OpenClawGatewayTests {
    let hub = PromptHub()
    let identity = OpenClawIdentity(privateKey: Curve25519.Signing.PrivateKey())
    let fake = FakeGateway()
    let gateway: OpenClawGateway

    init() {
        gateway = OpenClawGateway(hub: hub, identity: identity)
    }

    isolated deinit {
        gateway.stop()
        fake.stop()
    }

    func connect(token: String? = "secret") async throws {
        fake.expectedToken = "secret"
        let port = try await fake.start()
        gateway.start(url: URL(string: "ws://127.0.0.1:\(port)")!, token: token)
    }

    let approval: JSONValue = [
        "id": "appr-1",
        "request": ["command": "rm -rf build", "cwd": "/Users/me/app", "agentId": "main"],
        "createdAtMs": 1, "expiresAtMs": .number((Date.now.timeIntervalSince1970 + 120) * 1000),
    ]

    @Test func handshakeIsSignedAndAccepted() async throws {
        try await connect()
        #expect(await eventually { self.gateway.state == .connected })
        #expect(fake.connectedDeviceId == identity.deviceId)
    }

    @Test func wrongTokenIsReported() async throws {
        try await connect(token: "wrong")
        #expect(await eventually { if case .failed = self.gateway.state { true } else { false } })
        #expect(gateway.state == .failed("OpenClaw refused: gateway token mismatch"))
    }

    @Test func nonLocalGatewayIsRefused() {
        gateway.start(url: URL(string: "ws://192.168.1.9:18789")!, token: nil)
        #expect(gateway.state == .failed("192.168.1.9 isn't on this Mac; watchClaw only connects to a local OpenClaw gateway"))
    }

    @Test func approvalBecomesAWatchPromptAndTheAnswerIsRelayed() async throws {
        try await connect()
        #expect(await eventually { self.gateway.state == .connected })
        fake.push(event: "exec.approval.requested", payload: approval)
        #expect(await eventually { !self.hub.pending.isEmpty })

        let prompt = hub.pending[0]
        #expect(prompt.title == "Run: rm -rf build")
        #expect(prompt.body == "in /Users/me/app\nagent main")
        #expect(prompt.options.map(\.id) == ["allow-once", "allow-always", "deny"])
        #expect(prompt.risk == .high && prompt.source == "openclaw")

        _ = try hub.answer(promptId: prompt.id, optionId: "deny")
        #expect(await eventually { self.fake.requests.contains { $0.method == "exec.approval.resolve" } })
        let resolve = try #require(fake.requests.first { $0.method == "exec.approval.resolve" })
        #expect(resolve.params == ["id": "appr-1", "decision": "deny"])
    }

    @Test func approvalResolvedElsewhereIsWithdrawn() async throws {
        try await connect()
        #expect(await eventually { self.gateway.state == .connected })
        fake.push(event: "exec.approval.requested", payload: approval)
        #expect(await eventually { !self.hub.pending.isEmpty })
        fake.push(event: "exec.approval.resolved", payload: ["id": "appr-1", "decision": "allow-once"])
        #expect(await eventually { self.hub.pending.isEmpty })
        #expect(!fake.requests.contains { $0.method == "exec.approval.resolve" })
    }

    @Test func voiceRequestRunsOpenClawsAgent() async throws {
        try await connect()
        #expect(await eventually { self.gateway.state == .connected })
        let result = await gateway.ask("tidy my downloads folder")
        #expect(result == (true, "OpenClaw finished"))
        let agent = try #require(fake.requests.first { $0.method == "agent" })
        #expect(agent.params?["message"] == "tidy my downloads folder")
        #expect(agent.params?["idempotencyKey"]?.string?.isEmpty == false)
        #expect(fake.requests.first { $0.method == "agent.wait" }?.params?["runId"] == "run-1")
    }

    @Test func askWhileDisconnectedFailsClearly() async {
        let result = await gateway.ask("hello")
        #expect(result == (false, "Not connected to OpenClaw"))
    }
}

struct OpenClawMappingTests {
    @Test func unavailableAlwaysAllowIsNotOffered() throws {
        let prompt = try #require(OpenClawGateway.prompt(for: [
            "id": "a", "request": ["commandArgv": ["git", "push"], "unavailableDecisions": ["allow-always"]],
        ]))
        #expect(prompt.title == "Run: git push")
        #expect(prompt.options.map(\.id) == ["allow-once", "deny"])
    }

    @Test func requestsWithoutACommandAreIgnored() {
        #expect(OpenClawGateway.prompt(for: ["id": "a", "request": ["cwd": "/tmp"]]) == nil)
    }

    @Test func v2PayloadMatchesOpenClawsFormat() {
        let payload = OpenClawIdentity.authPayload(
            deviceId: "dev", clientId: "gateway-client", clientMode: "backend", role: "operator",
            scopes: ["operator.read", "operator.approvals"], signedAtMs: 1_737_264_000_000, token: nil, nonce: "n1")
        #expect(payload == "v2|dev|gateway-client|backend|operator|operator.read,operator.approvals|1737264000000||n1")
    }

    @Test func jsonNumbersStayIntegral() throws {
        let data = try JSONEncoder().encode(JSONValue.object(["ts": .number(1_737_264_000_000)]))
        #expect(String(decoding: data, as: UTF8.self) == #"{"ts":1737264000000}"#)
    }
}
