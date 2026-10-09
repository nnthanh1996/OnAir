import Foundation
import Network
import OnAirKit

/// Unix-domain socket between local tools (`onair ask`, `onair activity`, `onair notify`, `onair mcp`) and the host.
///
/// Protocol: the client sends one JSON line (`LocalRequest`), the host replies with one
/// JSON line, then closes: an `AskResponse` once the prompt is resolved, or an `ActivityAck`
/// right away.
/// Access control: the socket's directory is 0700 and the socket 0600, so only the
/// same macOS user can connect.
/// Limits: a client must send its request line within `requestTimeout` (an `ask` may then wait
/// as long as the user takes), and at most `maxConnections` are served at once; extra
/// connections are closed straight away.
public enum LocalSocket {
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/OnAir/host.sock").path(percentEncoded: false)
    }

    static let maxLine = 64 * 1024
    public static let requestTimeout: Duration = .seconds(5)
    public static let maxConnections = 32
}

public enum LocalSocketError: Error {
    case hostNotRunning(NWError)
    case badLine
}

@MainActor
public final class LocalSocketServer {
    private let hub: PromptHub
    private let activity: AgentActivity
    private let path: String
    private let deliver: @MainActor (NotifyRequest, SourceApp?) async -> Void
    private let agentFeed: @MainActor () -> [FeedItem]
    private let requestTimeout: Duration
    private let maxConnections: Int
    private var listener: NWListener?
    /// Connections being served right now (an `ask` stays open until it is answered).
    private(set) var openConnections = 0

    /// `deliver` receives each valid `onair notify` message; the host puts it in the feed.
    public init(
        hub: PromptHub, activity: AgentActivity, path: String = LocalSocket.defaultPath,
        requestTimeout: Duration = LocalSocket.requestTimeout, maxConnections: Int = LocalSocket.maxConnections,
        deliver: @escaping @MainActor (NotifyRequest, SourceApp?) async -> Void = { _, _ in },
        agentFeed: @escaping @MainActor () -> [FeedItem] = { [] }
    ) {
        self.hub = hub
        self.activity = activity
        self.path = path
        self.requestTimeout = requestTimeout
        self.maxConnections = maxConnections
        self.deliver = deliver
        self.agentFeed = agentFeed
    }

    /// Binds the socket and returns once it is accepting connections.
    public func start() async throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        unlink(path) // stale socket file from a previous run

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.handle(connection) }
        }
        let path = self.path
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    chmod(path, 0o600)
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
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        unlink(path)
    }

    private func handle(_ connection: NWConnection) {
        guard openConnections < maxConnections else { return connection.cancel() }
        openConnections += 1
        connection.start(queue: .main)
        // A client that never sends its line (a stuck hook) is dropped; cancelling the
        // connection fails the pending read. Stopped as soon as the line arrives.
        let deadline = RequestDeadline()
        let timeout = requestTimeout
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            deadline.expired = true
            connection.cancel()
        }
        Task {
            defer { openConnections -= 1 }
            let line: Data
            do {
                line = try await connection.receiveLine()
                timer.cancel()
            } catch {
                timer.cancel()
                if !deadline.expired { try? await connection.sendLine(AskResponse.rejected("malformed request")) }
                return connection.cancel()
            }
            let request: LocalRequest
            do {
                request = try JSONDecoder().decode(LocalRequest.self, from: line)
            } catch {
                try? await connection.sendLine(AskResponse.rejected("malformed request"))
                return connection.cancel()
            }
            switch request {
            case .ask(let ask):
                try? await connection.sendLine(await answer(ask, on: connection))
            case .activity(let report):
                guard report.isValid else {
                    try? await connection.sendLine(ActivityAck(ok: false, message: "id must be 1–128 characters"))
                    break
                }
                activity.report(id: report.id, working: report.working,
                                app: SourceApps.resolve(bundleID: report.appBundleID))
                try? await connection.sendLine(ActivityAck(ok: true))
            case .feed:
                try? await connection.sendLine(FeedReply(items: agentFeed()))
            case .notify(let notify):
                if let problem = notify.problem {
                    try? await connection.sendLine(ActivityAck(ok: false, message: problem))
                    break
                }
                await deliver(notify, SourceApps.resolve(bundleID: notify.appBundleID))
                try? await connection.sendLine(ActivityAck(ok: true))
            }
            connection.cancel()
        }
    }

    private func answer(_ request: AskRequest, on connection: NWConnection) async -> AskResponse {
        do {
            let prompt = try request.prompt(app: SourceApps.resolve(bundleID: request.appBundleID))
            // If the requester goes away (Ctrl-C, killed hook), withdraw its prompt.
            let hub = self.hub
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
                if isComplete || error != nil {
                    Task { @MainActor in hub.cancel(prompt.id) }
                }
            }
            return AskResponse(await hub.post(prompt))
        } catch {
            return .rejected(error.message)
        }
    }
}

/// Whether a connection was closed for not sending its request line in time.
@MainActor private final class RequestDeadline { var expired = false }

public enum LocalSocketClient {
    /// Sends `request` to the host and waits for the user's answer.
    public static func ask(_ request: AskRequest, path: String = LocalSocket.defaultPath) async throws -> AskResponse {
        try await exchange(.ask(request), path: path)
    }

    /// Tells the host an agent started or stopped working.
    public static func report(_ report: ActivityReport, path: String = LocalSocket.defaultPath) async throws -> ActivityAck {
        try await exchange(.activity(report), path: path)
    }

    /// Sends a one-way message to the host's feed.
    public static func notify(_ request: NotifyRequest, path: String = LocalSocket.defaultPath) async throws -> ActivityAck {
        try await exchange(.notify(request), path: path)
    }

    /// The agent-sourced part of the host's feed.
    public static func feed(path: String = LocalSocket.defaultPath) async throws -> [FeedItem] {
        let reply: FeedReply = try await exchange(.feed, path: path)
        return reply.items
    }

    private static func exchange<Response: Decodable>(_ request: LocalRequest, path: String) async throws -> Response {
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        defer { connection.cancel() }
        try await connection.ready()
        try await connection.sendLine(request)
        return try JSONDecoder().decode(Response.self, from: await connection.receiveLine())
    }
}

extension NWConnection {
    /// Starts the connection and waits for it to be usable. A missing socket shows up as
    /// `.waiting` rather than `.failed`, so both count as "host not running".
    func ready() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.stateUpdateHandler = nil
                    continuation.resume()
                case .waiting(let error), .failed(let error):
                    self?.stateUpdateHandler = nil
                    continuation.resume(throwing: LocalSocketError.hostNotRunning(error))
                default:
                    break
                }
            }
            start(queue: .global())
        }
    }

    func sendLine(_ value: some Encodable) async throws {
        var data = try JSONEncoder().encode(value)
        data.append(UInt8(ascii: "\n"))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Reads up to the first newline. Each side sends exactly one line, so nothing after it matters.
    func receiveLine() async throws -> Data {
        var buffer = Data()
        while true {
            let (chunk, isComplete) = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<(Data?, Bool), Error>) in
                receive(minimumIncompleteLength: 1, maximumLength: LocalSocket.maxLine) { data, _, isComplete, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: (data, isComplete)) }
                }
            }
            if let chunk { buffer.append(chunk) }
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) { return Data(buffer[..<newline]) }
            guard !isComplete, buffer.count < LocalSocket.maxLine else { throw LocalSocketError.badLine }
        }
    }
}
