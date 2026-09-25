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
        session.sendMessage(payload, replyHandler: { reply in
            let received = reply["received"] as? Bool ?? false
            Task { @MainActor in self.status = received ? .delivered : .failed("The watch didn't accept the code") }
        }, errorHandler: { _ in
            // Lost reachability mid-send: fall back to the queued transfer.
            session.transferUserInfo(payload)
            Task { @MainActor in self.status = .queued }
        })
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // the user switched to another watch
    }
}
