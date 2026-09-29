import Foundation
import Observation
import WatchClawKit
import WatchConnectivity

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

    private(set) var status: Status = .idle
    /// The watch's last reported state (paired Mac, connection, waiting questions).
    private(set) var watch: WatchSnapshot?
    /// Whether the watch app is running right now, so `watch` is live rather than last known.
    private(set) var watchAppOpen = false
    /// File data of the theme the watch should use; re-sent once the session is up.
    @ObservationIgnored private var themeData: Data?
    /// File data of every installed theme, offered on the watch's own picker.
    @ObservationIgnored private var libraryData: [Data] = []
    /// Called with a theme id the user picked on the watch, so this app can follow.
    @ObservationIgnored var onThemeChosen: ((String) -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return status = .failed("This iPhone can't talk to an Apple Watch") }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Validates `link` and sends it to the watch.
    func send(_ link: String) {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link), let info = PairingInfo(url: url) else {
            return status = .failed("That isn't a watchClaw pairing code. Use the QR code from Pair a device… on your Mac.")
        }
        guard info.expiresAt > .now else {
            return status = .failed("This pairing code has expired. Click Pair a device… on your Mac again.")
        }
        let session = WCSession.default
        guard session.activationState == .activated else { return status = .failed("Still connecting to your watch; try again in a moment") }
        guard session.isPaired else { return status = .failed("No Apple Watch is paired with this iPhone") }
        guard session.isWatchAppInstalled else {
            return status = .failed("Install watchClaw on your watch first (Watch app › My Watch › Available Apps)")
        }

        let payload = ["pairURL": link]
        status = .sending
        guard session.isReachable else {
            session.transferUserInfo(payload)
            return status = .queued
        }
        // WatchConnectivity calls these on its own queue. `@Sendable` keeps them from inheriting
        // this class's main-actor isolation, which Swift checks at runtime (it would trap).
        session.sendMessage(payload, replyHandler: { @Sendable reply in
            let received = reply["received"] as? Bool ?? false
            Task { @MainActor in self.status = received ? .delivered : .failed("The watch didn't accept the code") }
        }, errorHandler: { @Sendable _ in
            // Lost reachability mid-send: fall back to the queued transfer.
            WCSession.default.transferUserInfo(payload)
            Task { @MainActor in self.status = .queued }
        })
    }
}

extension WatchBridge {
    fileprivate func updateWatchState(_ context: [String: Any]) {
        if let data = context[WatchSnapshot.contextKey] as? Data, let snapshot = try? WatchSnapshot.decode(data) {
            watch = snapshot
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
        try? session.updateApplicationContext(["theme": themeData, "themes": libraryData])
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
        let data = context[WatchSnapshot.contextKey] as? Data
        Task { @MainActor in
            if let data, let snapshot = try? WatchSnapshot.decode(data) { self.watch = snapshot }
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
        guard let id = payload["themeID"] as? String else { return }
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
