import Foundation
import Observation
import OnAirKit
import WatchConnectivity

/// UserDefaults key (persisted) for `WatchBridge.unpairedFingerprint`.
private let unpairedDefaultsKey = "unpairedMac"

/// Hands a Mac's pairing link to the watch app over WatchConnectivity. The phone never keeps
/// the link: the watch pairs with the Mac itself, and the user approves it on the Mac.
@MainActor @Observable
final class WatchBridge: NSObject {
    enum Status: Equatable {
        case idle
        case sending
        /// The watch app got the link and is pairing now.
        case delivered
        /// The watch app wasn't reachable; watchOS delivers the link when it next runs.
        case queued
        case failed(String)
    }

    /// A reconnect asked for from this app.
    enum Reconnect: Equatable {
        case idle
        /// Sent to the watch; waiting for it to report it's connected again.
        case reconnecting
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var reconnectState: Reconnect = .idle
    @ObservationIgnored private var reconnectRequestedAt: Date?
    @ObservationIgnored private var reconnectEnd: Task<Void, Never>?
    /// The watch's last reported state (paired Mac, connection, waiting questions).
    private(set) var watch: WatchSnapshot?
    /// Whether the watch app is running right now, so `watch` is live rather than last known.
    private(set) var watchAppOpen = false
    /// Fingerprint of the Mac the watch was told to forget. Its pairing stays hidden until the
    /// watch reports it's gone, since the watch may not be running to act on the request yet.
    private(set) var unpairedFingerprint = UserDefaults.standard.string(forKey: unpairedDefaultsKey)
    /// File data of the theme the watch should use; re-sent once the session is up.
    @ObservationIgnored private var themeData: Data?
    /// File data of every installed theme, offered on the watch's own picker.
    @ObservationIgnored private var libraryData: [Data] = []
    /// Called with a theme id the user picked on the watch, so this app can follow.
    @ObservationIgnored var onThemeChosen: ((String) -> Void)?

    /// The watch's state, unless it shows the Mac it was just told to forget.
    var pairedWatch: WatchSnapshot? {
        guard let watch, let mac = watch.mac, mac.fingerprint != unpairedFingerprint else { return nil }
        return watch
    }

    /// Whether a pairing code could reach the watch app at all (a watch is paired with this
    /// iPhone and has OnAir installed), so the iPhone only asks the Mac for one when it can.
    var canHandOffToWatch: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    func activate() {
        guard WCSession.isSupported() else { return status = .failed("This iPhone can't talk to an Apple Watch") }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Validates `link` and sends it to the watch.
    func send(_ link: String) {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link), let info = PairingInfo(url: url) else {
            return status = .failed("That isn't a OnAir pairing code. Use the QR code from Pair a device… on your Mac.")
        }
        guard info.expiresAt > .now else {
            return status = .failed("This pairing code has expired. Click Pair a device… on your Mac again.")
        }
        let session = WCSession.default
        guard session.activationState == .activated else { return status = .failed("Still connecting to your watch; try again in a moment") }
        guard session.isPaired else { return status = .failed("No Apple Watch is paired with this iPhone") }
        guard session.isWatchAppInstalled else {
            return status = .failed("Install OnAir on your watch first (Watch app › My Watch › Available Apps)")
        }

        setUnpaired(nil) // pairing (again) with a Mac ends any earlier unpair
        let payload = [CompanionKey.pairURL: link]
        status = .sending
        guard session.isReachable else {
            session.transferUserInfo(payload)
            return status = .queued
        }
        // WatchConnectivity calls these on its own queue. `@Sendable` keeps them from inheriting
        // this class's main-actor isolation, which Swift checks at runtime (it would trap).
        session.sendMessage(payload, replyHandler: { @Sendable reply in
            let received = reply[CompanionKey.received] as? Bool ?? false
            Task { @MainActor in self.status = received ? .delivered : .failed("The watch didn't accept the code") }
        }, errorHandler: { @Sendable _ in
            // Lost reachability mid-send: fall back to the queued transfer.
            WCSession.default.transferUserInfo(payload)
            Task { @MainActor in self.status = .queued }
        })
    }
}

extension WatchBridge {
    /// Asks the watch to forget its Mac, and hides the pairing here right away. Sent live when
    /// the watch app is reachable, queued otherwise so it acts on it when it next runs.
    func unpair() {
        guard let mac = watch?.mac else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            return status = .failed("Can't reach your watch right now. Try again in a moment.")
        }
        setUnpaired(mac.fingerprint)
        status = .idle
        let payload = [CompanionKey.unpair: mac.fingerprint]
        guard session.isReachable else { return _ = session.transferUserInfo(payload) }
        // As in `send`: with a reply (the watch answers messages that expect one), and `@Sendable`
        // so the closures don't inherit this class's main-actor isolation.
        session.sendMessage(payload, replyHandler: { @Sendable _ in }, errorHandler: { @Sendable _ in
            WCSession.default.transferUserInfo(payload)
        })
    }

    fileprivate func setUnpaired(_ fingerprint: String?) {
        unpairedFingerprint = fingerprint
        UserDefaults.standard.set(fingerprint, forKey: unpairedDefaultsKey)
    }

    /// Takes a newer report from the watch; once it no longer shows the Mac we asked it to
    /// forget, that request is done.
    fileprivate func received(_ snapshot: WatchSnapshot) {
        watch = snapshot
        if let unpairedFingerprint, snapshot.mac?.fingerprint != unpairedFingerprint { setUnpaired(nil) }
        // Reconnected: a report from after the request that says so.
        if reconnectState == .reconnecting, case .connected = snapshot.connection,
           let requested = reconnectRequestedAt, snapshot.updatedAt > requested {
            finishReconnect(.idle)
        }
    }

    /// Asks the watch to drop its current connection attempt and reach its Mac again now.
    /// Only while the watch app is open: a closed app reconnects by itself when opened.
    func reconnect() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled, session.isReachable else {
            return finishReconnect(.failed("Open OnAir on your watch, then try again"))
        }
        reconnectRequestedAt = .now
        reconnectState = .reconnecting
        reconnectEnd?.cancel()
        reconnectEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.finishReconnect(.failed("Your watch couldn't reach the Mac"))
        }
        // `@Sendable` so the handlers don't inherit this class's main-actor isolation (see `send`).
        session.sendMessage([CompanionKey.reconnect: true], replyHandler: { @Sendable _ in }, errorHandler: { @Sendable _ in
            Task { @MainActor in self.finishReconnect(.failed("Couldn't reach your watch. Open OnAir on it and try again.")) }
        })
    }

    private func finishReconnect(_ state: Reconnect) {
        reconnectEnd?.cancel()
        reconnectEnd = nil
        reconnectState = state
        guard case .failed = state else { return }
        // A failure shows for a moment, then the card goes back to the watch's own status.
        reconnectEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.reconnectState = .idle
        }
    }

    fileprivate func updateWatchState(_ context: [String: Any]) {
        if let data = context[CompanionKey.snapshot] as? Data, let snapshot = try? WatchSnapshot.decode(data) {
            received(snapshot)
        }
        watchAppOpen = WCSession.default.isReachable
    }

    /// Publishes `theme` (and the current library) to the watch as application context: only
    /// the latest value is kept, and watchOS delivers it even if the watch app is closed.
    func sendTheme(_ theme: WatchTheme) {
        themeData = try? theme.fileData()
        publishTheme()
    }

    /// Publishes the installed themes so the watch's own picker can offer them too.
    func sendLibrary(_ themes: [WatchTheme]) {
        libraryData = themes.compactMap { try? $0.fileData() }
        publishTheme()
    }

    fileprivate func publishTheme() {
        let session = WCSession.default
        guard let themeData, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        try? session.updateApplicationContext([CompanionKey.theme: themeData, CompanionKey.themes: libraryData])
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.publishTheme()
            self.updateWatchState(WCSession.default.receivedApplicationContext)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let data = context[CompanionKey.snapshot] as? Data
        Task { @MainActor in
            if let data, let snapshot = try? WatchSnapshot.decode(data) { self.received(snapshot) }
            self.watchAppOpen = WCSession.default.isReachable
        }
    }

    /// The watch's own picker chose a theme: follow it here too. The phone re-publishes the
    /// (now-changed) selection, so the watch's context stays in sync with what it just picked.
    /// Sent live (`didReceiveMessage`) when this app is reachable, queued (`didReceiveUserInfo`)
    /// otherwise.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        applyThemeChoice(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        applyThemeChoice(userInfo)
    }

    private nonisolated func applyThemeChoice(_ payload: [String: Any]) {
        guard let id = payload[CompanionKey.themeID] as? String else { return }
        Task { @MainActor in self.onThemeChosen?(id) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.watchAppOpen = WCSession.default.isReachable }
    }
    /// E.g. the watch app just got installed: give it the current theme.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.publishTheme() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // the user switched to another watch
    }
}
