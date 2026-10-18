import CryptoKit
import Foundation
import OSLog

/// Link selection and connection outcomes: `log stream --predicate 'subsystem == "com.alannguyen.onair"'`.
private let log = Logger(subsystem: "com.alannguyen.onair", category: "link")

/// How a device reaches its Mac. `MacSession` takes one, so its state machine can be driven by
/// fake links in tests; apps use `live`.
public struct LinkConnector: Sendable {
    public typealias Reach = @MainActor @Sendable (_ hosts: [String], _ port: UInt16,
                                                   _ macKey: P256.Signing.PublicKey) async throws -> any DeviceLink

    /// Any transport: Wi‑Fi first, then Bluetooth LE.
    public var reach: Reach
    /// Wi‑Fi only; used to move a Bluetooth session back to Wi‑Fi.
    public var reachWiFi: Reach

    public init(reach: @escaping Reach, reachWiFi: @escaping Reach) {
        self.reach = reach
        self.reachWiFi = reachWiFi
    }

    /// Real Wi‑Fi (each advertised host name in turn), then Bluetooth LE.
    public static let live = LinkConnector(
        reach: { hosts, port, macKey in try await liveReach(hosts, port: port, pinning: macKey) },
        reachWiFi: { hosts, port, macKey in try await liveReachWiFi(hosts, port: port, pinning: macKey) }
    )

    /// Wi‑Fi first (each advertised host name in turn), then Bluetooth LE.
    @MainActor
    private static func liveReach(_ hosts: [String], port: UInt16, pinning macKey: P256.Signing.PublicKey) async throws -> any DeviceLink {
        if let wifi = try? await liveReachWiFi(hosts, port: port, pinning: macKey) { return wifi }
        try Task.checkCancellation()
        let ble = BLELink(macKeyId: macKey.keyId)
        // Generous: the first Bluetooth connection includes the OS pairing prompt.
        let started = ContinuousClock.now
        do {
            try await withDeadline(.seconds(30), closing: ble) { try await ble.connect() }
        } catch {
            log.error("Bluetooth failed after \(ContinuousClock.now - started, privacy: .public): \(error, privacy: .public)")
            throw error
        }
        log.info("Bluetooth connected in \(ContinuousClock.now - started, privacy: .public)")
        return ble
    }

    @MainActor
    private static func liveReachWiFi(_ hosts: [String], port: UInt16, pinning macKey: P256.Signing.PublicKey) async throws -> WiFiLink {
        var lastError: Error = URLError(.cannotFindHost)
        for host in hosts {
            let link = WiFiLink(pinnedKey: macKey)
            let started = ContinuousClock.now
            do {
                // Generous enough for a cold first connection; an unreachable host usually fails fast.
                try await withDeadline(.seconds(6), closing: link) { try await link.connect(host: host, port: port) }
                log.info("Wi‑Fi \(host, privacy: .public) connected in \(ContinuousClock.now - started, privacy: .public)")
                return link
            } catch {
                log.error("Wi‑Fi \(host, privacy: .public) failed after \(ContinuousClock.now - started, privacy: .public): \(error, privacy: .public)")
                link.close()
                lastError = error
            }
        }
        throw lastError
    }
}

/// Runs `operation`, closing `link` if it takes longer than `limit`; links fail
/// in-flight work on close, so this turns a hang into an error.
@MainActor
func withDeadline(_ limit: Duration, closing link: any DeviceLink, _ operation: () async throws -> Void) async throws {
    let timer = Task {
        try await Task.sleep(for: limit)
        link.close()
    }
    defer { timer.cancel() }
    try await operation()
}
