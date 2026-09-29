import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import SwiftUI
import WatchClawKit

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    let activity = AgentActivity()
    let registry = DeviceRegistry()
    private(set) var pairing: Pairing?
    var errors: [String] = []
    /// Present once the identity loaded; shown in the menu when Bluetooth can't serve.
    private(set) var bluetooth: BLETransport?
    let pushSettings = PushSettings()
    let agentSettings = AgentSettings()
    let openClawSettings = OpenClawSettings()
    /// Operator connection to a local OpenClaw gateway (approvals bridge, optional voice brain).
    private(set) var openClaw: OpenClawGateway?
    private(set) var pushNotifier: PushNotifier?
    /// Device sessions; its `connected` map says which watches are online and how.
    private(set) var router: SessionRouter?
    /// The Wi‑Fi port watches connect to, once the listener is up.
    private(set) var wifiPort: UInt16?
    /// Short fingerprint of this Mac's key, as watches and the iPhone app show it.
    private(set) var macFingerprint: String?
    /// Keychain and privacy permissions, for the Settings › Permissions pane.
    @ObservationIgnored private(set) lazy var permissions = Permissions(
        keychainLoaded: { [weak self] in self?.macFingerprint != nil },
        anyWatchConnected: { [weak self] in !(self?.router?.connected.isEmpty ?? true) }
    )
    @ObservationIgnored private let localSocket: LocalSocketServer
    @ObservationIgnored private var pairRequests: PairRequestPresenter?
    @ObservationIgnored private var wifi: WiFiTransport?

    init() {
        NSApplication.shared.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        localSocket = LocalSocketServer(hub: hub, activity: activity)
        Task { [localSocket] in
            do { try await localSocket.start() } catch { errors.append("Local socket failed: \(error)") }
        }
        do {
            let identity = try Identity.loadOrCreate()
            // The port paired watches know: the last one bound, else the default.
            let savedPort = UInt16(exactly: UserDefaults.standard.integer(forKey: Self.wifiPortKey)) ?? 0
            let preferredPort = savedPort == 0 ? WiFiTransport.defaultPort : savedPort
            let pairing = Pairing(identity: identity, port: preferredPort)
            let router = SessionRouter(
                identity: identity, hub: hub, activity: activity, registry: registry, pairing: pairing
            )
            // Another app may hold the port (e.g. a design tool on 47823): fall back to a nearby one.
            let wifi = WiFiTransport(router: router, identity: identity, port: preferredPort,
                                     fallbacks: [WiFiTransport.defaultPort] + WiFiTransport.fallbackPorts)
            let bluetooth = BLETransport(router: router, identity: identity)
            self.pairing = pairing
            self.router = router
            macFingerprint = String(identity.publicKey.keyId.prefix(8))
            pairRequests = PairRequestPresenter(pairing: pairing)
            self.wifi = wifi
            self.bluetooth = bluetooth
            let settings = pushSettings
            let pushNotifier = PushNotifier(hub: hub, registry: registry, router: router,
                                            credentials: { settings.credentials() })
            self.pushNotifier = pushNotifier
            // Voice requests: on-device model proposes, the watch approves, the Mac runs it.
            // The backend is read per request, so changing it in the menu applies to the next one.
            let agentSettings = agentSettings
            let agent = Agent(hub: hub, propose: { request, shortcuts in
                guard case .planner(let backend) = try await MainActor.run(body: { try agentSettings.brain() }) else {
                    throw AgentSettings.Problem.invalidURL // unreachable: OpenClaw requests are routed below
                }
                return try await backend.propose(request, shortcuts: shortcuts)
            })
            do {
                openClaw = OpenClawGateway(hub: hub, identity: try OpenClawIdentity.loadOrCreate())
            } catch {
                errors.append("Could not create the OpenClaw device key: \(error)")
            }
            router.askHandler = { [weak self] text in
                if agentSettings.kind == .openClaw {
                    guard let openClaw = self?.openClaw else { return (false, "OpenClaw isn't set up on this Mac") }
                    return await openClaw.ask(text)
                }
                return await agent.handle(text)
            }
            // Watches send recordings (watchOS can't transcribe); this Mac turns them into text.
            router.transcribe = { try await VoiceTranscription.transcribe($0) }
            applyOpenClawSettings()
            router.start()
            pushNotifier.start()
            bluetooth.start()
            Task {
                do {
                    let port = try await wifi.start()
                    pairing.port = port // new pairing codes carry the port actually in use
                    wifiPort = port
                    UserDefaults.standard.set(Int(port), forKey: Self.wifiPortKey)
                    if port != preferredPort {
                        errors.append("Port \(preferredPort) is in use by another app, so watchClaw is using port \(port). Pair your watch again.")
                    }
                } catch {
                    errors.append("Wi‑Fi listener failed: \(error)")
                }
            }
        } catch {
            errors.append("Could not load the Mac's identity from the Keychain: \(error)")
        }
    }

    /// Connects to (or disconnects from) OpenClaw per the current settings.
    func applyOpenClawSettings() {
        guard let openClaw else { return }
        guard openClawSettings.enabled else { return openClaw.stop() }
        guard let url = openClawSettings.url() else {
            return errors.append("OpenClaw gateway URL must be ws://127.0.0.1:<port> (a gateway on this Mac)")
        }
        openClaw.start(url: url, token: openClawSettings.token())
    }

    private static let wifiPortKey = "wifiPort"

    func revoke(_ device: Device) {
        do { try router?.revoke(device.keyId) } catch { errors.append("Could not remove \(device.name): \(error)") }
    }
}

@main
struct WatchClawHostApp: App {
    @State private var host = Host()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(host: host)
        } label: {
            Image(systemName: host.hub.pending.isEmpty ? "applewatch" : "applewatch.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)

        Window("watchClaw Settings", id: SettingsView.windowID) {
            SettingsView(host: host)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 720, height: 520)
    }
}
