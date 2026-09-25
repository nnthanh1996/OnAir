import Foundation
import Observation
import WatchClawKit

/// Operator connection to a local OpenClaw gateway (protocol v4), with two jobs:
/// - **Approvals bridge**: every `exec.approval.requested` becomes a watch prompt; the answer
///   goes back as `exec.approval.resolve`. Unanswered prompts are left to the gateway's own
///   timeout fallback, never auto-approved.
/// - **Voice brain**: `ask` hands a spoken request to OpenClaw's agent (`agent` + `agent.wait`);
///   any command it wants to run arrives on the watch through the bridge.
@MainActor @Observable
public final class OpenClawGateway {
    public enum State: Equatable, Sendable {
        case off
        case connecting
        case connected
        case failed(String)
    }

    public private(set) var state: State = .off

    static let clientId = "gateway-client"
    static let clientMode = "backend"
    static let role = "operator"
    /// `operator.approvals` is the scope the gateway broadcasts approval events to.
    static let scopes = ["operator.read", "operator.write", "operator.approvals"]

    @ObservationIgnored private let hub: PromptHub
    @ObservationIgnored private let identity: OpenClawIdentity
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
    /// OpenClaw approval id → the watch prompt showing it.
    @ObservationIgnored private var approvalPrompts: [String: UUID] = [:]

    public init(hub: PromptHub, identity: OpenClawIdentity) {
        self.hub = hub
        self.identity = identity
    }

    public enum Failure: LocalizedError, Equatable {
        case notConnected
        case notLocal(String)
        case protocolError(String)
        case rejected(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to OpenClaw"
            case .notLocal(let host): "\(host) isn't on this Mac; watchClaw only connects to a local OpenClaw gateway"
            case .protocolError(let detail): "Unexpected reply from OpenClaw: \(detail)"
            case .rejected(let message): "OpenClaw refused: \(message)"
            }
        }
    }

    // MARK: Lifecycle

    /// Keeps a connection to the gateway at `url` until `stop()`, reconnecting with backoff.
    public func start(url: URL, token: String?) {
        stop()
        guard let host = url.host(), AgentSettings.isLoopback(host) else {
            state = .failed(Failure.notLocal(url.host() ?? url.absoluteString).localizedDescription)
            return
        }
        loop = Task { [weak self] in
            var delay = Duration.seconds(1)
            while !Task.isCancelled {
                guard let self else { return }
                if await self.runConnection(url: url, token: token) { delay = .seconds(1) }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, .seconds(30))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        failPending(Failure.notConnected)
        withdrawApprovals()
        state = .off
    }

    /// One connection's lifetime; returns whether the handshake succeeded (resets backoff).
    private func runConnection(url: URL, token: String?) async -> Bool {
        state = .connecting
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.maximumMessageSize = 32 * 1024 * 1024
        self.socket = socket
        socket.resume()
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            if self.socket === socket { self.socket = nil }
            failPending(Failure.notConnected)
            withdrawApprovals()
        }
        do {
            try await handshake(on: socket, token: token)
        } catch {
            if !Task.isCancelled { state = .failed(error.localizedDescription) }
            return false
        }
        state = .connected
        do {
            while !Task.isCancelled { handle(try await Self.receive(on: socket)) }
        } catch {
            if !Task.isCancelled { state = .failed("Connection to OpenClaw lost") }
        }
        return true
    }

    private func handshake(on socket: URLSessionWebSocketTask, token: String?) async throws {
        let challenge = try await Self.receive(on: socket)
        guard challenge.type == "event", challenge.event == "connect.challenge",
              let nonce = challenge.payload?["nonce"]?.string, let ts = challenge.payload?["ts"]?.number
        else { throw Failure.protocolError("expected connect.challenge") }

        let signedAt = Int64(ts)
        let signature = try identity.sign(OpenClawIdentity.authPayload(
            deviceId: identity.deviceId, clientId: Self.clientId, clientMode: Self.clientMode, role: Self.role,
            scopes: Self.scopes, signedAtMs: signedAt, token: token, nonce: nonce
        ))
        var params: [String: JSONValue] = [
            "minProtocol": 4, "maxProtocol": 4,
            "client": [
                "id": .string(Self.clientId), "displayName": "watchClaw", "version": "0.1",
                "platform": "darwin", "mode": .string(Self.clientMode),
            ],
            "caps": ["exec-approvals"],
            "role": .string(Self.role),
            "scopes": .array(Self.scopes.map(JSONValue.string)),
            "device": [
                "id": .string(identity.deviceId), "publicKey": .string(identity.publicKeyBase64URL),
                "signature": .string(signature), "signedAt": .number(Double(signedAt)), "nonce": .string(nonce),
            ],
        ]
        if let token, !token.isEmpty { params["auth"] = ["token": .string(token)] }
        let connect = GatewayFrame.request("connect", params: .object(params))
        try await Self.send(connect, on: socket)

        // The connect response is the next `res` with our id; ignore anything before it.
        while true {
            let frame = try await Self.receive(on: socket)
            guard frame.type == "res", frame.id == connect.id else { continue }
            guard frame.ok == true else { throw Failure.rejected(Self.message(frame.error)) }
            guard frame.payload?["type"]?.string == "hello-ok" else { throw Failure.protocolError("expected hello-ok") }
            return
        }
    }

    // MARK: Frames

    private func handle(_ frame: GatewayFrame) {
        switch frame.type {
        case "res":
            guard let id = frame.id, let continuation = pending.removeValue(forKey: id) else { return }
            if frame.ok == true {
                continuation.resume(returning: frame.payload ?? .null)
            } else {
                continuation.resume(throwing: Failure.rejected(Self.message(frame.error)))
            }
        case "event":
            switch frame.event {
            case "exec.approval.requested": if let payload = frame.payload { present(payload) }
            case "exec.approval.resolved":
                // Decided elsewhere (OpenClaw's own UI, another reviewer): withdraw ours.
                if let id = frame.payload?["id"]?.string, let promptId = approvalPrompts.removeValue(forKey: id) {
                    hub.cancel(promptId)
                }
            default: break
            }
        default:
            break
        }
    }

    /// Sends a request and waits for its response payload.
    func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        guard let socket, state == .connected else { throw Failure.notConnected }
        let frame = GatewayFrame.request(method, params: params)
        return try await withCheckedThrowingContinuation { continuation in
            pending[frame.id!] = continuation
            Task {
                do {
                    try await Self.send(frame, on: socket)
                } catch {
                    pending.removeValue(forKey: frame.id!)?.resume(throwing: error)
                }
            }
        }
    }

    // MARK: Approvals bridge

    /// Decisions offered on the watch, in order; the first is the affirmative one.
    nonisolated static let allowOnce = Option(id: "allow-once", label: "Allow once")
    nonisolated static let allowAlways = Option(id: "allow-always", label: "Always allow")
    nonisolated static let deny = Option(id: "deny", label: "Deny")

    /// Turns one approval request into a watch prompt and relays the decision.
    private func present(_ payload: JSONValue) {
        guard let prompt = Self.prompt(for: payload), let approvalId = payload["id"]?.string,
              approvalPrompts[approvalId] == nil
        else { return }
        approvalPrompts[approvalId] = prompt.id
        Task {
            let outcome = await hub.post(prompt)
            guard approvalPrompts.removeValue(forKey: approvalId) != nil,
                  case .answered(let option) = outcome
            else { return } // expired/withdrawn: the gateway's timeout policy decides
            _ = try? await request("exec.approval.resolve", ["id": .string(approvalId), "decision": .string(option.id)])
        }
    }

    /// Maps `{id, request: {command, cwd, agentId, warningText, unavailableDecisions, …}, expiresAtMs}`.
    nonisolated static func prompt(for payload: JSONValue, now: Date = .now) -> Prompt? {
        guard payload["id"]?.string != nil, let request = payload["request"] else { return nil }
        let command = request["command"]?.string
            ?? request["systemRunPlan"]?["commandText"]?.string
            ?? request["commandArgv"]?.array?.compactMap(\.string).joined(separator: " ")
        guard let command, !command.isEmpty else { return nil }

        var details: [String] = []
        if let warning = request["warningText"]?.string, !warning.isEmpty { details.append("⚠️ \(warning)") }
        if let cwd = request["cwd"]?.string ?? request["systemRunPlan"]?["cwd"]?.string { details.append("in \(cwd)") }
        if let agent = request["agentId"]?.string, !agent.isEmpty { details.append("agent \(agent)") }

        let alwaysUnavailable = request["unavailableDecisions"]?.array?.contains(.string("allow-always")) ?? false
        let expiresAt = payload["expiresAtMs"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now + 120
        return Prompt(
            source: "openclaw",
            title: "Run: \(command.prefix(160))",
            body: details.isEmpty ? nil : details.joined(separator: "\n"),
            options: alwaysUnavailable ? [allowOnce, deny] : [allowOnce, allowAlways, deny],
            // Arbitrary shell commands: the watch asks for a deliberate second confirmation.
            risk: .high,
            expiresAt: min(max(expiresAt, now + 5), now + 3600)
        )
    }

    private func withdrawApprovals() {
        for promptId in approvalPrompts.values { hub.cancel(promptId) }
        approvalPrompts.removeAll()
    }

    // MARK: Voice brain

    /// Sends a spoken request to OpenClaw's agent and waits (up to 2 min) for the run to finish.
    public func ask(_ text: String) async -> (ok: Bool, message: String) {
        do {
            let accepted = try await request("agent", [
                "message": .string(text), "idempotencyKey": .string(UUID().uuidString), "deliver": false,
            ])
            guard let runId = accepted["runId"]?.string else { return (true, "Sent to OpenClaw") }
            let result = try await request("agent.wait", ["runId": .string(runId), "timeoutMs": 120_000])
            switch result["status"]?.string {
            case "ok", "completed", "done": return (true, "OpenClaw finished")
            case "timeout": return (true, "OpenClaw is still working")
            case let status: return (false, "OpenClaw run ended: \(status ?? "unknown")")
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: Helpers

    private func failPending(_ error: Error) {
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }

    private static func message(_ error: JSONValue?) -> String {
        error?["message"]?.string ?? error?["code"]?.string ?? "unknown error"
    }

    private static func send(_ frame: GatewayFrame, on socket: URLSessionWebSocketTask) async throws {
        try await socket.send(.string(String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)))
    }

    private static func receive(on socket: URLSessionWebSocketTask) async throws -> GatewayFrame {
        let data: Data
        switch try await socket.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw Failure.protocolError("unknown message")
        }
        return try JSONDecoder().decode(GatewayFrame.self, from: data)
    }
}
