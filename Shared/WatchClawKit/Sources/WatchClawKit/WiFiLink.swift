import CryptoKit
import Foundation

/// Device side of the Wi‑Fi transport: a WebSocket over TLS whose server must present
/// the pinned Mac key. System trust is never consulted; a mismatch fails the handshake.
///
/// Uses URLSession because it is the socket API watchOS permits (TN3135).
public final class WiFiLink: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let pinnedKey: P256.Signing.PublicKey
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?

    public init(pinnedKey: P256.Signing.PublicKey) {
        self.pinnedKey = pinnedKey
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    }

    /// Opens the socket and completes the handshake. Throws if the Mac can't be reached or isn't the pinned one.
    public func connect(host: String, port: UInt16) async throws {
        let task = session.webSocketTask(with: URL(string: "wss://\(host):\(port)/")!)
        task.maximumMessageSize = BLEFraming.maxFrameSize
        self.task = task
        task.resume()
        // The handshake runs lazily; a ping forces it and surfaces pin failures here.
        try await ping()
    }

    /// Round-trips a WebSocket ping. Also serves as keep-alive, since idle sockets get dropped.
    public func ping() async throws {
        guard let task else { throw URLError(.notConnectedToInternet) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    public func send(_ frame: Frame) async throws {
        guard let task else { throw URLError(.notConnectedToInternet) }
        try await task.send(.data(frame.encoded()))
    }

    public func receive() async throws -> Frame {
        guard let task else { throw URLError(.notConnectedToInternet) }
        switch try await task.receive() {
        case .data(let data): return try Frame.decode(data)
        case .string(let string): return try Frame.decode(Data(string.utf8))
        @unknown default: throw Frame.Failure.malformed
        }
    }

    public func close() {
        task?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              let key = SecCertificateCopyKey(leaf),
              let presented = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              presented == pinnedKey.x963Representation
        else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}
