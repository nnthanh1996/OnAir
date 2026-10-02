import Foundation
import OnAirKit
import WatchConnectivity

/// Receives pairing links and unpair requests from the OnAir iPhone app over
/// WatchConnectivity (Apple's encrypted channel between a paired iPhone and watch).
///
/// The phone sends a live message when this app is reachable and a queued `userInfo`
/// transfer otherwise, so a link scanned while the watch app is closed still arrives.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let pairURLKey = "pairURL"
    /// Application-context key holding the chosen theme's file data.
    static let themeKey = "theme"
    /// Application-context key holding the phone's installed themes (array of file data).
    static let themesKey = "themes"
    /// UserInfo key for a theme id chosen on the watch, sent back to the phone.
    static let themeIDKey = "themeID"
    /// The phone asks the watch to unpair; the value is the fingerprint of the Mac to forget.
    static let unpairKey = "unpair"
    /// The phone asks the watch to reconnect to its Mac now.
    static let reconnectKey = "reconnect"

    /// Set on the main actor before `activate()`; only read there.
    @MainActor weak var model: WatchModel?
    @MainActor weak var themes: ThemeStore?
    /// The latest snapshot waiting to be published, and the pending publish (coalesces bursts).
    @MainActor private var latest: WatchSnapshot?
    @MainActor private var publishing: Task<Void, Never>?

    @MainActor
    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        model?.onSnapshotChange = { [weak self] in self?.publish($0) }
        if let model { publish(model.snapshot) }
    }

    /// Sends the watch's state to the iPhone app as application context (latest value only,
    /// delivered even when the phone app is closed). Bursts of changes go out as one update.
    @MainActor
    func publish(_ snapshot: WatchSnapshot) {
        latest = snapshot
        guard publishing == nil else { return }
        publishing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            self.publishing = nil
            self.sendLatest()
        }
    }

    @MainActor
    private func sendLatest() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isCompanionAppInstalled,
              let data = try? latest?.encoded() else { return }
        try? session.updateApplicationContext([WatchSnapshot.contextKey: data])
    }

    /// Tells the phone the user picked a theme on the watch, so it switches too. Sent live when
    /// the phone app is reachable (instant); queued otherwise, so it still arrives.
    @MainActor
    func sendChosenTheme(_ id: String) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let payload = [Self.themeIDKey: id]
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: { @Sendable _ in
                WCSession.default.transferUserInfo(payload)
            })
        } else {
            session.transferUserInfo(payload)
        }
    }

    private func deliver(_ payload: [String: Any]) -> Bool {
        if let link = payload[Self.pairURLKey] as? String, let url = URL(string: link) {
            Task { @MainActor in await self.model?.pair(with: url) }
            return true
        }
        if payload[Self.reconnectKey] as? Bool == true {
            Task { @MainActor in self.model?.reconnect() }
            return true
        }
        if let fingerprint = payload[Self.unpairKey] as? String {
            Task { @MainActor in await self.model?.unpair(fingerprint: fingerprint) }
            return true
        }
        return false
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        // Pairing continues on the watch (and waits for approval on the Mac); the reply only
        // tells the phone the link arrived.
        replyHandler(["received": deliver(message)])
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        _ = deliver(userInfo)
    }

    /// The phone publishes the chosen theme, and its installed themes, as application context:
    /// only the latest value is kept, and it arrives even if this app wasn't running.
    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let themeData = context[Self.themeKey] as? Data
        let libraryFiles = context[Self.themesKey] as? [Data]
        Task { @MainActor in
            if let libraryFiles { self.themes?.setInstalled(libraryFiles) }
            if let themeData { self.themes?.apply(themeData) }
        }
    }

    @MainActor
    private func applyContext(_ context: [String: Any]) {
        if let files = context[Self.themesKey] as? [Data] { themes?.setInstalled(files) }
        if let data = context[Self.themeKey] as? Data { themes?.apply(data) }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.sendLatest() // anything that changed before activation finished
            // A theme (or library) chosen while this app was closed may be waiting in the received context.
            self.applyContext(WCSession.default.receivedApplicationContext)
        }
    }
}
