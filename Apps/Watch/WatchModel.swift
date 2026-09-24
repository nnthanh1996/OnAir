import CryptoKit
import Foundation
import Observation
import WatchClawKit
import WatchKit

/// The Mac this watch is paired with. Public data only; persisted in UserDefaults.
struct PairedMac: Codable, Equatable {
    let hosts: [String]
    let port: UInt16
    let macPublicKey: Data

    func key() throws -> P256.Signing.PublicKey {
        try P256.Signing.PublicKey(x963Representation: macPublicKey)
    }
}

@MainActor @Observable
final class WatchModel {
    enum Status: Equatable {
        case unpaired
        case pairing
        case connecting
        case connected
        case offline(String)
    }

    private(set) var status: Status
    /// Pending decisions, oldest first.
    private(set) var prompts: [Prompt] = []
    /// Short feedback line: result of the last choice, or the last error.
    private(set) var banner: String?

    @ObservationIgnored private var mac: PairedMac?
    @ObservationIgnored private var link: WiFiLink?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var replay = ReplayGuard()
    @ObservationIgnored private var deviceKey: DeviceKey?
    /// Prompts we already buzzed for, so a resend after reconnecting stays silent.
    @ObservationIgnored private var notified: Set<UUID> = []

    private static let macDefaultsKey = "pairedMac"

    init() {
        mac = UserDefaults.standard.data(forKey: Self.macDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        status = mac == nil ? .unpaired : .offline("Not connected")
    }

    private func key() throws -> DeviceKey {
        if let deviceKey { return deviceKey }
        let key = try DeviceKey.loadOrCreate()
        deviceKey = key
        return key
    }

    // MARK: Pairing

    /// Registers this watch with the Mac described by a `watchclaw://pair` link.
    /// The Mac then asks its user to approve, so this can take up to a minute.
    func pair(with url: URL) async {
        guard let info = PairingInfo(url: url) else { return banner = "Invalid pairing link" }
        guard info.expiresAt > .now else { return banner = "Pairing code expired. Start again on the Mac." }
        disconnect()
        status = .pairing
        banner = "Approve this watch on your Mac"
        do {
            let key = try key()
            let link = try await reach(info.hosts, port: info.port, pinning: try info.macKey())
            defer { link.close() }
            try await link.send(key.seal(.register(
                publicKey: key.publicKey.x963Representation,
                deviceName: WKInterfaceDevice.current().name,
                pairingToken: info.token,
                apnsToken: nil
            )))
            switch try open(await link.receive(), from: try info.macKey()) {
            case .registered:
                let mac = PairedMac(hosts: info.hosts, port: info.port, macPublicKey: info.macPublicKey)
                UserDefaults.standard.set(try JSONEncoder().encode(mac), forKey: Self.macDefaultsKey)
                self.mac = mac
                banner = "Paired"
                connect()
            case .error(_, let message):
                banner = message
                status = mac == nil ? .unpaired : .offline("Not connected")
            default:
                throw Frame.Failure.malformed
            }
        } catch {
            banner = "Pairing failed: \(error.localizedDescription)"
            status = mac == nil ? .unpaired : .offline("Not connected")
        }
    }

    // MARK: Connection

    /// Keeps a connection to the paired Mac, reconnecting with backoff, until `disconnect()`.
    func connect() {
        guard loop == nil, let mac else { return }
        loop = Task { [weak self] in
            var delay = Duration.seconds(1)
            while !Task.isCancelled {
                guard let self else { return }
                if await self.runSession(mac) { delay = .seconds(1) }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, .seconds(30))
            }
        }
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        link?.close()
        link = nil
        if mac != nil { status = .offline("Not connected") }
    }

    /// One connection's lifetime. Returns whether it got connected at all (resets backoff).
    private func runSession(_ mac: PairedMac) async -> Bool {
        status = .connecting
        let link: WiFiLink
        let macKey: P256.Signing.PublicKey
        do {
            macKey = try mac.key()
            link = try await reach(mac.hosts, port: mac.port, pinning: macKey)
        } catch {
            status = .offline("Mac not reachable")
            return false
        }
        self.link = link
        status = .connected
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                try? await link.ping()
            }
        }
        defer {
            keepAlive.cancel()
            link.close()
            if self.link === link { self.link = nil }
        }
        do {
            // The Mac is the source of truth: drop what we had (some may have closed while we
            // were away) and rebuild from its resend of everything still pending.
            prompts.removeAll()
            try await send(.sync)
            while !Task.isCancelled {
                handle(try open(await link.receive(), from: macKey))
            }
        } catch {
            if !Task.isCancelled { status = .offline("Connection lost") }
        }
        return true
    }

    /// Tries each advertised host name in order.
    private func reach(_ hosts: [String], port: UInt16, pinning macKey: P256.Signing.PublicKey) async throws -> WiFiLink {
        var lastError: Error = URLError(.cannotFindHost)
        for host in hosts {
            let link = WiFiLink(pinnedKey: macKey)
            do {
                try await link.connect(host: host, port: port)
                return link
            } catch {
                link.close()
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: Messages

    /// Verifies a frame is from the pinned Mac, fresh and not replayed.
    private func open(_ frame: Frame, from macKey: P256.Signing.PublicKey) throws -> Message {
        let envelope = try frame.open { $0 == macKey.keyId ? macKey : nil }
        try replay.check(envelope)
        return envelope.message
    }

    private func handle(_ message: Message) {
        switch message {
        case .prompt(let prompt):
            guard prompt.expiresAt > .now else { return }
            if let index = prompts.firstIndex(where: { $0.id == prompt.id }) {
                prompts[index] = prompt
            } else {
                prompts.append(prompt)
            }
            if notified.insert(prompt.id).inserted {
                WKInterfaceDevice.current().play(.notification)
            }
        case .promptClosed(let id, _):
            prompts.removeAll { $0.id == id }
            notified.remove(id)
        case .result(_, let message):
            banner = message
        case .error(_, let message):
            banner = message
        default:
            break
        }
    }

    private func send(_ message: Message) async throws {
        guard let link else { throw URLError(.notConnectedToInternet) }
        try await link.send(key().seal(message))
    }

    /// Sends the user's choice. The prompt disappears when the Mac confirms with `promptClosed`.
    func choose(_ option: Option, for prompt: Prompt) async {
        do {
            try await send(.choose(promptId: prompt.id, optionId: option.id))
            WKInterfaceDevice.current().play(.click)
        } catch {
            banner = "Not sent: not connected to your Mac"
            WKInterfaceDevice.current().play(.failure)
        }
    }

    /// Drops prompts whose deadline passed while no `promptClosed` arrived (e.g. offline).
    func pruneExpired(now: Date = .now) {
        prompts.removeAll { $0.expiresAt <= now }
    }
}
