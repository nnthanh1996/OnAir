import Foundation
import WatchClawKit
import WatchConnectivity

/// Receives pairing links from the watchClaw iPhone app over WatchConnectivity (Apple's
/// encrypted channel between a paired iPhone and watch) and starts pairing with them.
///
/// The phone sends a live message when this app is reachable and a queued `userInfo`
/// transfer otherwise, so a link scanned while the watch app is closed still arrives.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let pairURLKey = "pairURL"
    /// Application-context key holding the chosen theme's file data.
    static let themeKey = "theme"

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

    private func deliver(_ payload: [String: Any]) -> Bool {
        guard let link = payload[Self.pairURLKey] as? String, let url = URL(string: link) else { return false }
        Task { @MainActor in await self.model?.pair(with: url) }
        return true
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        // Pairing continues on the watch (and waits for approval on the Mac); the reply only
        // tells the phone the link arrived.
        replyHandler(["received": deliver(message)])
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        _ = deliver(userInfo)
    }

    /// The phone publishes the chosen theme as application context: only the latest value is
    /// kept, and it arrives even if this app wasn't running when it was chosen.
    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context[Self.themeKey] as? Data else { return }
        Task { @MainActor in self.themes?.apply(data) }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.sendLatest() // anything that changed before activation finished
            // A theme chosen while this app was closed may be waiting in the received context.
            if let data = WCSession.default.receivedApplicationContext[Self.themeKey] as? Data { self.themes?.apply(data) }
        }
    }
}
