import Foundation

/// A Mac this device unpaired from while it couldn't reach it. It's told the next time it can be
/// reached, so it stops listing (and trusting) this device too. Persisted under `pendingUnpair`
/// so a relaunch still delivers it.
@MainActor
final class PendingUnpair {
    static let defaultsKey = "pendingUnpair"

    private let defaults: UserDefaults
    private let connector: LinkConnector
    private let deviceKey: CachedDeviceKey

    private(set) var mac: PairedMac? {
        didSet { defaults.set(mac.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.defaultsKey) }
    }
    private var delivery: Task<Void, Never>?

    /// Reads what's stored without writing back (an undecodable value is left as it is).
    init(defaults: UserDefaults, connector: LinkConnector, deviceKey: CachedDeviceKey) {
        self.defaults = defaults
        self.connector = connector
        self.deviceKey = deviceKey
        mac = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
    }

    /// Remembers `mac` and tries to tell it right away.
    func record(_ mac: PairedMac) {
        self.mac = mac
        deliver()
    }

    /// Tells the Mac from an earlier unpair, if any, over a short connection of its own. Kept
    /// for a later try when the Mac can't be reached (asleep, away, Wi‑Fi off).
    func deliver() {
        guard let pending = mac, delivery == nil else { return }
        delivery = Task { [weak self] in
            defer { self?.delivery = nil }
            guard let self, let macKey = try? pending.key(),
                  let link = try? await self.connector.reach(pending.hosts, pending.port, macKey)
            else { return }
            defer { link.close() }
            do {
                try await link.send(deviceKey.get().seal(.unpair))
                // The Mac closes the connection once it has removed this device; wait for that
                // (briefly) so the frame isn't cut off by closing first.
                try? await withDeadline(.seconds(5), closing: link) { _ = try await link.receive() }
                guard self.mac == pending else { return } // re-paired meanwhile
                self.mac = nil
            } catch {
                // Not sent: try again next time.
            }
        }
    }

    /// Paired with that Mac again: telling it about the earlier unpair would undo this.
    func cancel(ifFor macPublicKey: Data) {
        guard mac?.macPublicKey == macPublicKey else { return }
        delivery?.cancel()
        delivery = nil
        mac = nil
    }
}
