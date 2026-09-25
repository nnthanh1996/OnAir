import Foundation
import WatchConnectivity

/// Receives pairing links from the watchClaw iPhone app over WatchConnectivity (Apple's
/// encrypted channel between a paired iPhone and watch) and starts pairing with them.
///
/// The phone sends a live message when this app is reachable and a queued `userInfo`
/// transfer otherwise, so a link scanned while the watch app is closed still arrives.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let pairURLKey = "pairURL"

    /// Set on the main actor before `activate()`; only read there.
    @MainActor weak var model: WatchModel?

    @MainActor
    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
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

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
}
