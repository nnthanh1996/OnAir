import Foundation
import Network

/// Unix-domain socket between local tools (`watchclaw ask`) and the host.
///
/// Protocol: the client sends one JSON line (`AskRequest`), the host replies with one
/// JSON line (`AskResponse`) once the prompt is resolved, then closes.
/// Access control: the socket's directory is 0700 and the socket 0600, so only the
/// same macOS user can connect.
public enum LocalSocket {
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/watchClaw/host.sock").path(percentEncoded: false)
    }

    static let maxLine = 64 * 1024
}

public enum LocalSocketError: Error {
    case hostNotRunning(NWError)
    case badLine
}

@MainActor
public final class LocalSocketServer {
    private let hub: PromptHub
    private let path: String
    private var listener: NWListener?

    public init(hub: PromptHub, path: String = LocalSocket.defaultPath) {
        self.hub = hub
        self.path = path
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
        connection.start(queue: .main)
        Task {
            let response: AskResponse
            do {
                let line = try await connection.receiveLine()
                let prompt = try JSONDecoder().decode(AskRequest.self, from: line).prompt()
                // If the requester goes away (Ctrl-C, killed hook), withdraw its prompt.
                let hub = self.hub
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
                    if isComplete || error != nil {
                        Task { @MainActor in hub.cancel(prompt.id) }
                    }
                }
                response = AskResponse(await hub.post(prompt))
            } catch let error as AskRequestError {
                response = .rejected(error.message)
            } catch {
                response = .rejected("malformed request")
            }
            try? await connection.sendLine(response)
            connection.cancel()
        }
    }
}

public enum LocalSocketClient {
    /// Sends `request` to the host and waits for the user's answer.
    public static func ask(_ request: AskRequest, path: String = LocalSocket.defaultPath) async throws -> AskResponse {
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        defer { connection.cancel() }
        try await connection.ready()
        try await connection.sendLine(request)
        return try JSONDecoder().decode(AskResponse.self, from: await connection.receiveLine())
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
