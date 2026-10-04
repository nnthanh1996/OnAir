import CryptoKit
import Foundation
import Observation
import OSLog

/// Link selection and connection outcomes: `log stream --predicate 'subsystem == "com.alannguyen.onair"'`.
private let log = Logger(subsystem: "com.alannguyen.onair", category: "link")

/// A device's paired session with the Mac: pairing, connecting with backoff, Wi‑Fi/Bluetooth
/// selection, signed frames, unpairing. Owners (the watch, the iPhone) react through callbacks.
@MainActor @Observable
public final class MacSession {
    public enum Status: Equatable, Sendable {
        case unpaired
        case pairing
        case connecting
        case connected(LinkKind)
        case offline(String)
    }

    public private(set) var status: Status { didSet { if status != oldValue { onStatusChange?() } } }
    public private(set) var mac: PairedMac? { didSet { if mac != oldValue { onStatusChange?() } } }
    /// A short message for the UI (pairing errors, "Your Mac no longer recognizes this device").
    public private(set) var notice: String? { didSet { if notice != oldValue { onStatusChange?() } } }

    /// Called for every verified, fresh, non-replayed message from the Mac.
    @ObservationIgnored public var onMessage: ((Message) -> Void)?
    /// Called at the start of every connection so the owner can drop state the Mac is about to resend.
    @ObservationIgnored public var onSessionStart: (() -> Void)?
    /// Called after `sync` is sent on a new connection; the owner sends extras (e.g. its push token).
    @ObservationIgnored public var onConnected: ((_ send: (Message) async throws -> Void) async -> Void)?
    /// Called when the Mac no longer honors this device and the pairing was dropped.
    @ObservationIgnored public var onForgotten: (() -> Void)?
    /// Called whenever `status`, `mac` or `notice` changes.
    @ObservationIgnored public var onStatusChange: (() -> Void)?

    @ObservationIgnored private let role: DeviceRole
    @ObservationIgnored private let deviceName: @MainActor () -> String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let maxReconnectDelay: Duration

    @ObservationIgnored private var link: (any DeviceLink)?
    /// A Mac this device unpaired from while it couldn't reach it. It's told the next time it can
    /// be reached, so it stops listing (and trusting) this device too.
    @ObservationIgnored private var pendingUnpair: PairedMac? {
        didSet { defaults.set(pendingUnpair.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.pendingUnpairKey) }
    }
    @ObservationIgnored private var unpairDelivery: Task<Void, Never>?
    /// A Wi‑Fi link found while running on Bluetooth; the next session adopts it.
    @ObservationIgnored private var upgrade: WiFiLink?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var replay = ReplayGuard()
    @ObservationIgnored private var deviceKey: DeviceKey?
    @ObservationIgnored private var noticeReset: Task<Void, Never>?

    private static let macDefaultsKey = "pairedMac"
    private static let pendingUnpairKey = "pendingUnpair"

    /// Retries start at 1 s and double up to `maxReconnectDelay`, so short drops recover quickly
    /// while a Mac that's off or away costs little battery. Opening the app always starts over
    /// with an immediate attempt.
    public init(role: DeviceRole, deviceName: @escaping @MainActor () -> String,
                defaults: UserDefaults = .standard, maxReconnectDelay: Duration = .seconds(300)) {
        self.role = role
        self.deviceName = deviceName
        self.defaults = defaults
        self.maxReconnectDelay = maxReconnectDelay
        let stored = defaults.data(forKey: Self.macDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        mac = stored
        pendingUnpair = defaults.data(forKey: Self.pendingUnpairKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        status = stored == nil ? .unpaired : .offline("Not connected")
    }

    public var isConnected: Bool {
        if case .connected = status, link != nil { return true }
        return false
    }

    private func key() throws -> DeviceKey {
        if let deviceKey { return deviceKey }
        let key = try DeviceKey.loadOrCreate()
        deviceKey = key
        return key
    }

    // MARK: Pairing

    /// Registers this device with the Mac described by a `onair://pair` link.
    /// The Mac then asks its user to approve, so this can take up to a minute.
    public func pair(with url: URL, apnsToken: Data?) async {
        guard let info = PairingInfo(url: url) else { return notice = "Invalid pairing link" }
        guard info.expiresAt > .now else { return notice = "Pairing code expired. Start again on the Mac." }
        disconnect()
        status = .pairing
        notice = "Approve this device on your Mac"
        do {
            let key = try key()
            let link = try await reach(info.hosts, port: info.port, pinning: try info.macKey())
            defer { link.close() }
            try await link.send(key.seal(.register(
                publicKey: key.publicKey.x963Representation,
                deviceName: deviceName(),
                pairingToken: info.token,
                apnsToken: apnsToken,
                role: role
            )))
            switch try open(await link.receive(), from: try info.macKey()) {
            case .registered:
                let mac = PairedMac(hosts: info.hosts, port: info.port, macPublicKey: info.macPublicKey)
                defaults.set(try JSONEncoder().encode(mac), forKey: Self.macDefaultsKey)
                self.mac = mac
                // Paired with that Mac again: telling it about the earlier unpair would undo this.
                if pendingUnpair?.macPublicKey == mac.macPublicKey { cancelPendingUnpair() }
                show("Paired") // clears itself; the status line is enough afterwards
                // The app may have become active while we waited for approval and started a
                // loop for the previous Mac; replace it with one for this Mac.
                disconnect()
                connect()
            case .error(_, let message):
                notice = message
                status = mac == nil ? .unpaired : .offline(message)
                connect() // back to the previously paired Mac, if any
            default:
                throw Frame.Failure.malformed
            }
        } catch {
            notice = "Pairing failed: \(error.localizedDescription)"
            status = mac == nil ? .unpaired : .offline(notice ?? "Pairing failed")
            connect() // back to the previously paired Mac, if any
        }
    }

    // MARK: Connection

    /// Keeps a connection to the paired Mac, reconnecting with backoff, until `disconnect()`.
    public func connect() {
        deliverPendingUnpair() // the app is running again: a good moment to try
        // Not while pairing: a loop for the previously paired Mac would fail against the new
        // one and overwrite the pairing status. Pairing reconnects itself when it finishes.
        guard status != .pairing, let mac else { return }
        if let loop {
            // Already retrying, maybe waiting out a long backoff (e.g. the Mac slept for
            // hours). Coming back to the app means "now": retry at once.
            guard case .offline = status else { return }
            loop.cancel()
            self.loop = nil
        }
        loop = Task { [weak self] in
            var delay = Duration.seconds(1)
            while !Task.isCancelled {
                // Ends once this Mac is forgotten or replaced by a new pairing.
                guard let self, self.mac == mac else { return }
                if await self.runSession(mac) { delay = .seconds(1) }
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, self.maxReconnectDelay)
            }
        }
    }

    /// Drops whatever connection or retry is in progress and connects again now.
    public func reconnect() {
        guard mac != nil, status != .pairing else { return }
        disconnect()
        connect()
    }

    public func disconnect() {
        loop?.cancel()
        loop = nil
        link?.close()
        link = nil
        upgrade?.close()
        upgrade = nil
        if mac != nil { status = .offline("Not connected") }
    }

    /// One connection's lifetime. Returns whether the Mac accepted this device (resets backoff);
    /// a TLS connection the Mac then refuses must not count, or retries would hammer it.
    private func runSession(_ mac: PairedMac) async -> Bool {
        status = .connecting
        let link: any DeviceLink
        let macKey: P256.Signing.PublicKey
        do {
            macKey = try mac.key()
            if let upgrade {
                self.upgrade = nil
                link = upgrade
            } else {
                link = try await reach(mac.hosts, port: mac.port, pinning: macKey)
            }
        } catch {
            if !Task.isCancelled { status = .offline("Mac not reachable") }
            return false
        }
        // Cancelled while connecting (e.g. pairing with a new Mac started): don't adopt the link.
        guard !Task.isCancelled else {
            link.close()
            return false
        }
        self.link = link
        // Still `.connecting`: only the Mac's first reply shows it accepted this device.
        var accepted = false
        let background = Task { [weak self] in
            if let wifi = link as? WiFiLink {
                // A ping every 20 s keeps an idle WebSocket open and notices a Mac that went
                // silent (asleep, off the network): no pong within 10 s ends the session, and
                // the loop reconnects instead of waiting on a dead connection.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled else { return }
                    do {
                        try await self?.withDeadline(.seconds(10), closing: wifi) { try await wifi.ping() }
                    } catch {
                        link.close()
                        return
                    }
                }
            } else {
                // On Bluetooth: move back to Wi‑Fi as soon as it's reachable again.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, let wifi = try? await self.reachWiFi(mac.hosts, port: mac.port, pinning: macKey)
                    else { continue }
                    guard !Task.isCancelled else { return wifi.close() }
                    self.upgrade = wifi
                    link.close() // ends this session; the next one adopts `upgrade`
                    return
                }
            }
        }
        defer {
            background.cancel()
            link.close()
            if self.link === link { self.link = nil }
        }
        do {
            // The Mac is the source of truth: the owner drops what it had and rebuilds from the
            // Mac's resend of everything still pending.
            onSessionStart?()
            try await send(.sync)
            await onConnected?(send)
            while !Task.isCancelled {
                let message = try open(await link.receive(), from: macKey)
                if case .error(let code, _) = message, code == "unauthenticated" {
                    // Signed by the pinned Mac: it really doesn't know this device (removed on
                    // the Mac, or this device's key was lost). Retrying can't help.
                    forgetMac(notice: "Your Mac no longer recognizes this device. Pair it again.")
                    return false
                }
                if !accepted {
                    accepted = true
                    status = .connected(link.kind)
                }
                onMessage?(message)
            }
        } catch {
            if !Task.isCancelled, upgrade == nil { status = .offline(accepted ? "Connection lost" : "Mac not reachable") }
        }
        return accepted
    }

    /// Unpairs from the Mac with `fingerprint` (the one the owner was showing). The Mac is told
    /// too, so it stops listing and trusting this device: right away when connected, otherwise
    /// as soon as it can be reached. A request for a Mac this device has since replaced is ignored.
    public func unpair(fingerprint: String) async {
        guard let mac, (try? mac.key().keyId.prefix(8)).map(String.init) == fingerprint else { return }
        var told = false
        if case .connected = status { told = (try? await send(.unpair)) != nil }
        disconnect()
        forgetMac(notice: nil)
        if !told {
            pendingUnpair = mac
            deliverPendingUnpair()
        }
    }

    /// Tells the Mac from an earlier unpair, if any, over a short connection of its own. Kept
    /// for a later try when the Mac can't be reached (asleep, away, Wi‑Fi off).
    private func deliverPendingUnpair() {
        guard let pending = pendingUnpair, unpairDelivery == nil else { return }
        unpairDelivery = Task { [weak self] in
            defer { self?.unpairDelivery = nil }
            guard let self, let macKey = try? pending.key(),
                  let link = try? await self.reach(pending.hosts, port: pending.port, pinning: macKey)
            else { return }
            defer { link.close() }
            do {
                try await link.send(key().seal(.unpair))
                // The Mac closes the connection once it has removed this device; wait for that
                // (briefly) so the frame isn't cut off by closing first.
                try? await withDeadline(.seconds(5), closing: link) { _ = try await link.receive() }
                guard self.pendingUnpair == pending else { return } // re-paired meanwhile
                self.pendingUnpair = nil
            } catch {
                // Not sent: try again next time.
            }
        }
    }

    private func cancelPendingUnpair() {
        unpairDelivery?.cancel()
        unpairDelivery = nil
        pendingUnpair = nil
    }

    /// Drops the pairing (the Mac no longer honors it, or the user unpaired); the user pairs
    /// again from scratch.
    private func forgetMac(notice message: String?) {
        mac = nil
        defaults.removeObject(forKey: Self.macDefaultsKey)
        // Cancelled, not just dropped: a loop left sleeping out its backoff would wake up beside
        // the new one if this same Mac is paired again meanwhile, and run a second session.
        loop?.cancel()
        loop = nil
        onForgotten?()
        status = .unpaired
        notice = message
    }

    /// Shows `message` as the notice for a few seconds.
    private func show(_ message: String) {
        notice = message
        noticeReset?.cancel()
        noticeReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, self?.notice == message else { return }
            self?.notice = nil
        }
    }

    /// Wi‑Fi first (each advertised host name in turn), then Bluetooth LE.
    private func reach(_ hosts: [String], port: UInt16, pinning macKey: P256.Signing.PublicKey) async throws -> any DeviceLink {
        if let wifi = try? await reachWiFi(hosts, port: port, pinning: macKey) { return wifi }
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

    private func reachWiFi(_ hosts: [String], port: UInt16, pinning macKey: P256.Signing.PublicKey) async throws -> WiFiLink {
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

    /// Runs `operation`, closing `link` if it takes longer than `limit`; links fail
    /// in-flight work on close, so this turns a hang into an error.
    private func withDeadline(_ limit: Duration, closing link: any DeviceLink, _ operation: () async throws -> Void) async throws {
        let timer = Task {
            try await Task.sleep(for: limit)
            link.close()
        }
        defer { timer.cancel() }
        try await operation()
    }

    // MARK: Messages

    /// Verifies a frame is from the pinned Mac, fresh and not replayed.
    private func open(_ frame: Frame, from macKey: P256.Signing.PublicKey) throws -> Message {
        let envelope = try frame.open { $0 == macKey.keyId ? macKey : nil }
        try replay.check(envelope)
        return envelope.message
    }

    public func send(_ message: Message) async throws {
        guard let link else { throw URLError(.notConnectedToInternet) }
        try await link.send(key().seal(message))
    }

    /// Starts connecting if needed and waits until the Mac session is up (or `timeout` passes).
    public func waitUntilConnected(timeout: Duration) async -> Bool {
        connect()
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if isConnected { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
}
