import CryptoKit
import Foundation
@testable import OnAirKit

/// An in-memory `DeviceLink`. Frames pushed with `push` come out of `receive()`; `close()` fails
/// a pending `receive()` (the contract real links keep and `MacSession` relies on).
final class FakeLink: DeviceLink, @unchecked Sendable {
    let kind: LinkKind
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<Frame, Error>.Continuation
    private var iterator: AsyncThrowingStream<Frame, Error>.AsyncIterator
    private var _sent: [Frame] = []
    private var _closed = false
    /// Runs after each frame is sent (e.g. the Mac closing the link after `unpair`).
    var afterSend: (@Sendable (FakeLink) -> Void)?

    init(kind: LinkKind = .wifi) {
        self.kind = kind
        let (stream, continuation) = AsyncThrowingStream<Frame, Error>.makeStream()
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    var sent: [Frame] { lock.withLock { _sent } }
    var isClosed: Bool { lock.withLock { _closed } }

    func push(_ frame: Frame) { continuation.yield(frame) }

    func send(_ frame: Frame) async throws {
        try lock.withLock {
            guard !_closed else { throw URLError(.networkConnectionLost) }
            _sent.append(frame)
        }
        afterSend?(self)
    }

    func receive() async throws -> Frame {
        // `MacSession` receives from one task at a time.
        var it = lock.withLock { iterator }
        let frame = try await it.next()
        lock.withLock { iterator = it }
        guard let frame else { throw URLError(.networkConnectionLost) }
        return frame
    }

    func close() {
        lock.withLock { _closed = true }
        continuation.finish(throwing: URLError(.networkConnectionLost))
    }
}

/// The Mac's side: its signing key, the pairing a device stores, and frames it signs.
struct FakeMac {
    let key = P256.Signing.PrivateKey()
    var pairedMac: PairedMac {
        PairedMac(hosts: ["m.local"], port: 1, macPublicKey: key.publicKey.x963Representation)
    }

    func frame(_ message: Message) throws -> Frame {
        try Frame.seal(message, keyId: key.publicKey.keyId) { try key.signature(for: $0) }
    }

    func pairingURL(token: String = "t") -> URL {
        PairingInfo(hosts: pairedMac.hosts, port: 1, macPublicKey: pairedMac.macPublicKey,
                    token: token, expiresAt: .now.addingTimeInterval(300)).url
    }
}

/// Hands out queued links (or fails when there are none) and counts every attempt.
@MainActor
final class FakeConnector {
    var links: [FakeLink] = []
    private(set) var reachCount = 0
    private(set) var reachWiFiCount = 0
    /// When set, `reach` waits here until the test resumes it.
    var holdNextReach = false
    private(set) var held: CheckedContinuation<any DeviceLink, Error>?

    var connector: LinkConnector {
        LinkConnector(
            reach: { [self] _, _, _ in
                reachCount += 1
                if holdNextReach {
                    holdNextReach = false
                    return try await withCheckedThrowingContinuation { held = $0 }
                }
                return try next()
            },
            reachWiFi: { [self] _, _, _ in
                reachWiFiCount += 1
                throw URLError(.cannotFindHost)
            }
        )
    }

    private func next() throws -> any DeviceLink {
        guard !links.isEmpty else { throw URLError(.cannotFindHost) }
        return links.removeFirst()
    }

    func resumeHeld(throwing error: Error) {
        held?.resume(throwing: error)
        held = nil
    }
}

/// Polls `condition` (on the main actor) until it holds or `timeout` passes.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
