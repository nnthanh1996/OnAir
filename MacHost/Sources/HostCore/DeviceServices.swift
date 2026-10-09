import Foundation
import Observation
import OnAirKit

/// Everything that serves paired devices once the Mac's key is loaded: pairing, device sessions
/// (with the feed and voice wired in), push, and the Wi‑Fi and Bluetooth listeners. The app
/// builds one after the Keychain unlock; tests build it with a scratch `UserDefaults` and
/// without Bluetooth.
@MainActor @Observable
public final class DeviceServices {
    /// Where the last bound Wi‑Fi port is kept, so paired devices keep reaching it.
    public static let wifiPortKey = "wifiPort"

    /// How starting the Wi‑Fi listener went.
    public struct ListenResult: Equatable, Sendable {
        /// The bound port, nil when listening failed.
        public var port: UInt16?
        /// What to tell the user, if anything.
        public var problem: String?
    }

    public let pairing: Pairing
    /// Device sessions; its `connected` map says which devices are online and how.
    public let router: SessionRouter
    public let pushNotifier: PushNotifier
    /// Nil when built without Bluetooth (tests).
    public let bluetooth: BLETransport?
    /// Short fingerprint of this Mac's key, as watches and the iPhone app show it.
    public let macFingerprint: String
    /// The Wi‑Fi port devices connect to, once the listener is up.
    public private(set) var wifiPort: UInt16?

    @ObservationIgnored private let wifi: WiFiTransport
    @ObservationIgnored private let preferredPort: UInt16
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listening: Task<ListenResult, Never>?

    /// Builds and wires the services without starting them. `fallbacks` are tried when the
    /// saved port is taken by another app.
    public init(
        identity: Identity, hub: PromptHub, activity: AgentActivity, registry: DeviceRegistry,
        feed: FeedEngine?, voiceDesk: VoiceDesk?,
        pushCredentials: @escaping @MainActor () -> APNsCredentials?,
        defaults: UserDefaults = .standard,
        fallbacks: [UInt16] = [WiFiTransport.defaultPort] + WiFiTransport.fallbackPorts,
        bluetooth: Bool = true
    ) {
        // The port paired devices know: the last one bound, else the default.
        let preferredPort = Self.preferredPort(saved: defaults.integer(forKey: Self.wifiPortKey))
        let pairing = Pairing(identity: identity, port: preferredPort)
        let router = SessionRouter(
            identity: identity, hub: hub, activity: activity, registry: registry, pairing: pairing
        )
        // Another app may hold the port (e.g. a design tool on 47823): fall back to a nearby one.
        wifi = WiFiTransport(router: router, identity: identity, port: preferredPort, fallbacks: fallbacks)
        self.bluetooth = bluetooth ? BLETransport(router: router, identity: identity) : nil
        self.pairing = pairing
        self.router = router
        self.preferredPort = preferredPort
        self.defaults = defaults
        macFingerprint = identity.publicKey.fingerprint
        pushNotifier = PushNotifier(hub: hub, registry: registry, router: router, credentials: pushCredentials)
        // The feed: phones get a snapshot on sync and every (throttled) change; ratings train it.
        if let feed {
            router.feedProvider = { [feed] in feed.snapshot() }
            router.onFeedback = { [feed] id, signal in feed.feedback(itemId: id, signal: signal) }
        }
        router.voiceDesk = voiceDesk
    }

    /// Starts sessions, push and Bluetooth, then the Wi‑Fi listener in the background
    /// (`listened()` waits for it).
    public func start() {
        guard listening == nil else { return }
        router.start()
        pushNotifier.start()
        bluetooth?.start()
        listening = Task { await listen() }
    }

    /// Waits until the Wi‑Fi listener bound a port (or failed). Nil before `start()`.
    @discardableResult
    public func listened() async -> ListenResult? {
        await listening?.value
    }

    /// Stops listening and drops every session.
    public func stop() {
        listening?.cancel()
        listening = nil
        wifi.stop()
        bluetooth?.stop()
        pushNotifier.stop()
        router.stop()
    }

    private func listen() async -> ListenResult {
        do {
            let port = try await wifi.start()
            pairing.port = port // new pairing codes carry the port actually in use
            wifiPort = port
            defaults.set(Int(port), forKey: Self.wifiPortKey)
            return ListenResult(port: port, problem: Self.portProblem(preferred: preferredPort, bound: port))
        } catch {
            return ListenResult(port: nil, problem: "Wi‑Fi listener failed: \(error)")
        }
    }

    /// The port to try first: the saved one, else the default.
    public static func preferredPort(saved: Int) -> UInt16 {
        let saved = UInt16(exactly: saved) ?? 0
        return saved == 0 ? WiFiTransport.defaultPort : saved
    }

    /// Paired devices only know the preferred port, so moving off it needs saying.
    public static func portProblem(preferred: UInt16, bound: UInt16) -> String? {
        bound == preferred ? nil
            : "Port \(preferred) is in use by another app, so OnAir is using port \(bound). Pair your watch again."
    }
}
