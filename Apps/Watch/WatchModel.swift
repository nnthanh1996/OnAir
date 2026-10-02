import CryptoKit
import Foundation
import Observation
import OSLog
import OnAirKit
import WatchKit

/// Link selection and connection outcomes: `log stream --predicate 'subsystem == "com.alannguyen.onair"'`.
private let log = Logger(subsystem: "com.alannguyen.onair", category: "link")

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
        case connected(LinkKind)
        case offline(String)
    }

    private(set) var status: Status { didSet { if status != oldValue { snapshotChanged() } } }
    /// Pending decisions, oldest first.
    private(set) var prompts: [Prompt] = [] {
        didSet {
            guard prompts != oldValue else { return }
            snapshotChanged()
            // A failed choice is moot once its question is gone (answered elsewhere, expired).
            if let failed = failedChoice, !prompts.contains(where: { $0.id == failed.prompt.id }) { failedChoice = nil }
        }
    }
    /// Short feedback line: result of the last choice, or the last error.
    private(set) var banner: String?
    /// Whether an agent on the Mac is busy (`activity` messages). Only meaningful while connected.
    private(set) var agentWorking = false
    /// True from sending a voice request until the Mac reports how it went.
    private(set) var thinking = false
    /// The Mac app we last heard from (a question or agent activity), for its icon.
    private(set) var lastApp: SourceApp?
    /// The option just sent, shown for a moment as confirmation.
    private(set) var justSent: String?
    /// A choice that couldn't be sent; the "Not sent" screen offers to try it again.
    private(set) var failedChoice: FailedChoice?

    struct FailedChoice: Equatable {
        let option: Option
        let prompt: Prompt
    }

    /// What the screen expresses, derived from the connection and what's happening on the Mac.
    var mood: Mood {
        guard case .connected = status else { return .dormant }
        if justSent != nil { return .chosen }
        return (agentWorking || thinking) ? .working : .idle
    }

    @ObservationIgnored private var mac: PairedMac? { didSet { if mac != oldValue { snapshotChanged() } } }
    /// Told whenever the snapshot for the iPhone app changes (pairing, connection, questions).
    @ObservationIgnored var onSnapshotChange: ((WatchSnapshot) -> Void)?
    @ObservationIgnored private var link: (any DeviceLink)?
    /// A Mac this watch unpaired from while it couldn't reach it. It's told the next time it can
    /// be reached, so it stops listing (and trusting) this watch too.
    @ObservationIgnored private var pendingUnpair: PairedMac? {
        didSet { UserDefaults.standard.set(pendingUnpair.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.pendingUnpairKey) }
    }
    @ObservationIgnored private var unpairDelivery: Task<Void, Never>?
    /// A Wi‑Fi link found while running on Bluetooth; the next session adopts it.
    @ObservationIgnored private var upgrade: WiFiLink?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var replay = ReplayGuard()
    @ObservationIgnored private var deviceKey: DeviceKey?
    /// Prompts we already buzzed for, so a resend after reconnecting stays silent.
    @ObservationIgnored private var notified: Set<UUID> = []
    @ObservationIgnored private var choseReset: Task<Void, Never>?
    /// The label of a choice just sent; the Mac's `result` echoing it is not news.
    @ObservationIgnored private var pendingChoiceEcho: String?
    @ObservationIgnored private var bannerReset: Task<Void, Never>?
    /// APNs token, so the Mac can wake us when a decision arrives while we're suspended.
    @ObservationIgnored private var pushToken: Data?

    private static let macDefaultsKey = "pairedMac"
    private static let pendingUnpairKey = "pendingUnpair"

    /// This watch's state for the iPhone app.
    var snapshot: WatchSnapshot {
        let pairedMac = mac.map { mac in
            WatchSnapshot.PairedMac(
                name: mac.hosts.first.map { $0.hasSuffix(".local") ? String($0.dropLast(6)) : $0 } ?? "Mac",
                fingerprint: (try? mac.key().keyId.prefix(8)).map(String.init) ?? "?"
            )
        }
        let connection: WatchSnapshot.Connection = switch status {
        case .unpaired: .unpaired
        case .pairing: .pairing
        case .connecting: .connecting
        case .connected(let kind): .connected(kind)
        case .offline(let reason): .offline(reason)
        }
        return WatchSnapshot(mac: pairedMac, connection: connection, pending: prompts.map(WatchSnapshot.PendingQuestion.init))
    }

    private func snapshotChanged() {
        onSnapshotChange?(snapshot)
    }

    init() {
        mac = UserDefaults.standard.data(forKey: Self.macDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        pendingUnpair = UserDefaults.standard.data(forKey: Self.pendingUnpairKey)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        status = mac == nil ? .unpaired : .offline("Not connected")
    }

    private func key() throws -> DeviceKey {
        if let deviceKey { return deviceKey }
        let key = try DeviceKey.loadOrCreate()
        deviceKey = key
        return key
    }

    /// Called when watchOS hands us a (possibly new) APNs token. Sent now if connected,
    /// otherwise with the next connection.
    func setPushToken(_ token: Data) {
        guard token != pushToken else { return }
        pushToken = token
        Task { try? await send(.pushToken(token)) }
    }

    // MARK: Pairing

    /// Registers this watch with the Mac described by a `onair://pair` link.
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
                apnsToken: pushToken,
                role: .watch
            )))
            switch try open(await link.receive(), from: try info.macKey()) {
            case .registered:
                let mac = PairedMac(hosts: info.hosts, port: info.port, macPublicKey: info.macPublicKey)
                UserDefaults.standard.set(try JSONEncoder().encode(mac), forKey: Self.macDefaultsKey)
                self.mac = mac
                // Paired with that Mac again: telling it about the earlier unpair would undo this.
                if pendingUnpair?.macPublicKey == mac.macPublicKey { cancelPendingUnpair() }
                show("Paired") // clears itself; the status line is enough afterwards
                // The app may have become active while we waited for approval and started a
                // loop for the previous Mac; replace it with one for this Mac.
                disconnect()
                connect()
            case .error(_, let message):
                banner = message
                status = mac == nil ? .unpaired : .offline(message)
                connect() // back to the previously paired Mac, if any
            default:
                throw Frame.Failure.malformed
            }
        } catch {
            banner = "Pairing failed: \(error.localizedDescription)"
            status = mac == nil ? .unpaired : .offline(banner ?? "Pairing failed")
            connect() // back to the previously paired Mac, if any
        }
    }

    // MARK: Connection

    /// Longest wait between reconnect attempts. Retries start at 1 s and double, so short drops
    /// recover quickly while a Mac that's off or away costs little battery. Opening the app
    /// always starts over with an immediate attempt.
    static let maxReconnectDelay = Duration.seconds(300)

    /// Keeps a connection to the paired Mac, reconnecting with backoff, until `disconnect()`.
    func connect() {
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
                delay = min(delay * 2, Self.maxReconnectDelay)
            }
        }
    }

    /// Drops whatever connection or retry is in progress and connects again now (asked for
    /// from the iPhone app).
    func reconnect() {
        guard mac != nil, status != .pairing else { return }
        disconnect()
        connect()
    }

    func disconnect() {
        loop?.cancel()
        loop = nil
        link?.close()
        link = nil
        upgrade?.close()
        upgrade = nil
        if mac != nil { status = .offline("Not connected") }
    }

    /// One connection's lifetime. Returns whether the Mac accepted this watch (resets backoff);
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
        // Still `.connecting`: only the Mac's first reply shows it accepted this watch.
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
            // The Mac is the source of truth: drop what we had (some may have closed while we
            // were away) and rebuild from its resend of everything still pending.
            prompts.removeAll()
            agentWorking = false // the Mac's reply to sync says whether it still is
            // A request sent on an earlier connection can't report back on this one.
            thinking = false
            try await send(.sync)
            if let pushToken { try await send(.pushToken(pushToken)) }
            while !Task.isCancelled {
                let message = try open(await link.receive(), from: macKey)
                if case .error(let code, _) = message, code == "unauthenticated" {
                    // Signed by the pinned Mac: it really doesn't know this watch (removed on
                    // the Mac, or this watch's key was lost). Retrying can't help.
                    forgetMac(banner: "Your Mac no longer recognizes this watch. Pair it again.")
                    return false
                }
                if !accepted {
                    accepted = true
                    status = .connected(link.kind)
                }
                handle(message)
            }
        } catch {
            if !Task.isCancelled, upgrade == nil { status = .offline(accepted ? "Connection lost" : "Mac not reachable") }
        }
        return accepted
    }

    /// The iPhone app asks this watch to unpair from the Mac with `fingerprint` (the one it was
    /// showing). The Mac is told too, so it stops listing and trusting this watch: right away
    /// when connected, otherwise as soon as it can be reached. A request for a Mac this watch
    /// has since replaced is ignored.
    func unpair(fingerprint: String) async {
        guard let mac, (try? mac.key().keyId.prefix(8)).map(String.init) == fingerprint else { return }
        var told = false
        if case .connected = status { told = (try? await send(.unpair)) != nil }
        disconnect()
        forgetMac(banner: nil)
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
                // The Mac closes the connection once it has removed this watch; wait for that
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
    private func forgetMac(banner message: String?) {
        mac = nil
        UserDefaults.standard.removeObject(forKey: Self.macDefaultsKey)
        loop = nil // the loop ends at its next turn, since `mac` changed
        prompts.removeAll()
        status = .unpaired
        banner = message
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

    private func handle(_ message: Message) {
        switch message {
        case .prompt(let prompt):
            guard prompt.expiresAt > .now else { return }
            if let app = prompt.app { lastApp = app }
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
        case .activity(let working, let app):
            agentWorking = working
            if let app { lastApp = app }
        case .thinking:
            thinking = true
        case .result(_, let message):
            // The reply to our own choice just repeats its label; it neither ends a voice
            // request nor needs showing (the Sent screen already did).
            if let echo = pendingChoiceEcho, echo == message {
                pendingChoiceEcho = nil
                break
            }
            thinking = false
            show(message)
        case .error(_, let message):
            thinking = false
            show(message)
        default:
            break
        }
    }

    private func send(_ message: Message) async throws {
        guard let link else { throw URLError(.notConnectedToInternet) }
        try await link.send(key().seal(message))
    }

    enum AskError: Error {
        case notPaired, unreachable
    }

    /// Sends a request (dictated to Siri) to the Mac, connecting first if needed. Its model
    /// proposes a plan, which comes back as a normal prompt to approve; the outcome arrives
    /// as the banner.
    func ask(_ text: String) async throws(AskError) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        guard mac != nil else { throw .notPaired }
        guard await waitUntilConnected(timeout: .seconds(8)) else { throw .unreachable }
        do {
            thinking = true
            try await send(.ask(id: UUID(), text: String(request.prefix(500))))
        } catch {
            thinking = false
            throw .unreachable
        }
    }

    /// Starts connecting if needed and waits until the Mac session is up (or `timeout` passes).
    private func waitUntilConnected(timeout: Duration) async -> Bool {
        connect()
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if case .connected = status, link != nil { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// Shows a result (e.g. a voice request's outcome) under the status for a few seconds.
    private func show(_ message: String) {
        banner = message
        bannerReset?.cancel()
        bannerReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, self?.banner == message else { return }
            self?.banner = nil
        }
    }

    /// Sends the user's choice. The prompt disappears when the Mac confirms with `promptClosed`.
    func choose(_ option: Option, for prompt: Prompt) async {
        do {
            pendingChoiceEcho = option.label // before sending: the reply can beat the send's completion
            try await send(.choose(promptId: prompt.id, optionId: option.id))
            WKInterfaceDevice.current().play(.click)
            justSent = option.label
            choseReset?.cancel()
            choseReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.justSent = nil
            }
        } catch {
            pendingChoiceEcho = nil
            failedChoice = FailedChoice(option: option, prompt: prompt)
            WKInterfaceDevice.current().play(.failure)
        }
    }

    /// Sends the failed choice again; if it fails again, the "Not sent" screen comes back.
    func retryFailedChoice() async {
        guard let failed = failedChoice else { return }
        failedChoice = nil
        await choose(failed.option, for: failed.prompt)
    }

    /// Back to the question, which is still waiting.
    func dismissFailedChoice() {
        failedChoice = nil
    }

    /// Drops prompts whose deadline passed while no `promptClosed` arrived (e.g. offline).
    func pruneExpired(now: Date = .now) {
        prompts.removeAll { $0.expiresAt <= now }
    }
}
