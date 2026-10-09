import AppIntents
import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import Security
import SwiftUI
import OnAirKit

/// Whether this Mac's secrets (its identity key and saved tokens) are loaded from the Keychain.
enum KeychainAccess: Equatable {
    /// Not read yet: no watch is paired, so nothing needs the Mac's key until pairing.
    case notNeeded
    /// Reading, which may wait for the macOS "allow access" dialog.
    case waiting
    case allowed
    case failed(String)
}

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    let activity = AgentActivity()
    let registry = DeviceRegistry()
    private(set) var pairing: Pairing?
    /// Problems for the menu bar panel, one line per source; fixed ones clear.
    private(set) var problems = ProblemLog()
    /// Present once the identity loaded; shown in the menu when Bluetooth can't serve.
    private(set) var bluetooth: BLETransport?
    let pushSettings = PushSettings()
    let agentSettings = AgentSettings()
    let openClawSettings = OpenClawSettings()
    let feedSettings = FeedSettings()
    /// Which pane the main window shows; owned here so Siri can open it on Approvals.
    let windowState = MainWindowState()
    /// Opens (or brings forward) the main window. Set by the menu bar label, which exists from launch.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// Shows the waiting questions, e.g. after Siri said "Approve it in OnAir."
    func showApprovals() {
        windowState.pane = .approvals
        openMainWindow?()
    }
    /// Feedback from the phone (important / not important), kept on disk.
    let learner = Learner(file: Host.learnerFile)
    /// Ranked activity for the phone. Built in `init`; it publishes through the router once
    /// that exists (after the Keychain unlock), and sends nothing before.
    @ObservationIgnored private(set) lazy var feed = FeedEngine(
        settings: feedSettings, reader: NotificationReader(), learner: learner, model: FoundationModelsRanking(),
        publish: { [weak self] in self?.router?.publishFeed($0) }
    )
    /// Siri's requests from every device. Lazy, so Siri on this Mac works before `start(with:)`.
    /// The model is read per request, so changing it in Preferences applies to the next one.
    @ObservationIgnored private(set) lazy var voiceDesk = VoiceDesk(
        hub: hub, activity: activity,
        feedItems: { [weak self] in self?.feed.items ?? [] },
        mark: { [weak self] id, signal in self?.feed.feedback(itemId: id, signal: signal) },
        propose: { [agentSettings] request, shortcuts in
            try await MainActor.run(body: { try agentSettings.backend() }).propose(request, shortcuts: shortcuts)
        },
        execute: { await ActionRunner().run($0) },
        shortcuts: { (try? await ActionRunner.shortcutNames()) ?? [] }
    )
    /// Operator connection to a local OpenClaw gateway (approvals bridge).
    private(set) var openClaw: OpenClawGateway?
    private(set) var pushNotifier: PushNotifier?
    /// Device sessions; its `connected` map says which devices are online and how.
    private(set) var router: SessionRouter?
    /// The Wi‑Fi port watches connect to, once the listener is up.
    private(set) var wifiPort: UInt16?
    /// Short fingerprint of this Mac's key, as watches and the iPhone app show it.
    private(set) var macFingerprint: String?
    private(set) var keychain = KeychainAccess.notNeeded
    /// Keychain and privacy permissions, for the Preferences › Permissions section.
    @ObservationIgnored private(set) lazy var permissions = Permissions(
        keychain: { [weak self] in self?.keychain ?? .notNeeded },
        unlockKeychain: { [weak self] in await self?.unlock() },
        anyDeviceConnected: { [weak self] in !(self?.router?.connected.isEmpty ?? true) }
    )
    @ObservationIgnored private let secrets = SecretStore()
    @ObservationIgnored private var unlocking: Task<Bool, Never>?
    @ObservationIgnored private let localSocket: LocalSocketServer
    @ObservationIgnored private var pairRequests: PairRequestPresenter?
    @ObservationIgnored private var wifi: WiFiTransport?
    /// Starting the Wi‑Fi listener; done once it has bound a port (or failed).
    @ObservationIgnored private var listening: Task<Void, Never>?

    init() {
        // `feed` is lazy and `self` isn't usable yet, so deliver through a box filled in below.
        let delivery = Delivery()
        localSocket = LocalSocketServer(hub: hub, activity: activity) { request, app in
            await delivery.feed?.notify(request, app: app)
        } agentFeed: {
            delivery.feed?.agentItems() ?? []
        }
        // The feed runs from launch, independent of pairing and the Keychain; it publishes
        // through the router only once that exists.
        delivery.feed = feed
        feed.start(hub: hub, activity: activity)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.feed.stop() }
        }
        Task { [localSocket] in
            do { try await localSocket.start() } catch { problems.set(.localSocket, "Local socket failed: \(error)") }
        }
        // Paired watches need the Mac's key to connect, so read it now. Otherwise wait until
        // pairing: the first launch never asks for Keychain access.
        if !registry.devices.isEmpty {
            Task { await unlock() }
        }
    }

    /// Loads the secrets from the Keychain (macOS may ask to allow it) and starts serving
    /// watches. Concurrent calls share one attempt; after a failure, calling again retries.
    @discardableResult
    func unlock() async -> Bool {
        if let unlocking { return await unlocking.value }
        let attempt = Task { await loadSecretsAndStart() }
        unlocking = attempt
        let ok = await attempt.value
        if !ok { unlocking = nil }
        return ok
    }

    /// Unlocks if needed, then opens a pairing window.
    func beginPairing() async {
        guard await unlock() else { return }
        // A pairing code carries the Wi‑Fi port, so wait until the listener has bound one:
        // it may not be the saved port (another app can hold it).
        await listening?.value
        pairing?.begin()
    }

    private func loadSecretsAndStart() async -> Bool {
        keychain = .waiting
        do {
            let loaded = try await secrets.load()
            let identity = try await Identity.load(from: secrets)
            pushSettings.use(loaded, store: secrets)
            openClawSettings.use(loaded, store: secrets)
            do {
                openClaw = OpenClawGateway(hub: hub, identity: try await OpenClawIdentity.load(from: secrets))
                problems.set(.openClawKey, nil)
            } catch {
                problems.set(.openClawKey, "Could not create the OpenClaw device key: \(error)")
            }
            start(with: identity)
            keychain = .allowed
            return true
        } catch IdentityError.keychain(let status) where status == errSecAuthFailed || status == errSecUserCanceled {
            keychain = .failed("Keychain access was denied. OnAir needs it to keep this Mac's key.")
        } catch {
            keychain = .failed("Couldn't read the Keychain: \(error)")
        }
        return false
    }

    /// Starts pairing, device sessions, push and the Wi‑Fi/Bluetooth listeners with the Mac's key.
    private func start(with identity: Identity) {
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
        macFingerprint = identity.publicKey.fingerprint
        pairRequests = PairRequestPresenter(pairing: pairing)
        self.wifi = wifi
        self.bluetooth = bluetooth
        let settings = pushSettings
        let pushNotifier = PushNotifier(hub: hub, registry: registry, router: router,
                                        credentials: { settings.credentials() })
        self.pushNotifier = pushNotifier
        // The feed: phones get a snapshot on sync and every (throttled) change; ratings train it.
        let feed = feed
        router.feedProvider = { [feed] in feed.snapshot() }
        router.onFeedback = { [feed] id, signal in feed.feedback(itemId: id, signal: signal) }
        router.voiceDesk = voiceDesk
        applyOpenClawSettings()
        router.start()
        pushNotifier.start()
        bluetooth.start()
        listening = Task {
            do {
                let port = try await wifi.start()
                pairing.port = port // new pairing codes carry the port actually in use
                wifiPort = port
                UserDefaults.standard.set(Int(port), forKey: Self.wifiPortKey)
                problems.set(.wifi, port == preferredPort ? nil
                    : "Port \(preferredPort) is in use by another app, so OnAir is using port \(port). Pair your watch again.")
            } catch {
                problems.set(.wifi, "Wi‑Fi listener failed: \(error)")
            }
        }
    }

    /// Connects to (or disconnects from) OpenClaw per the current settings.
    func applyOpenClawSettings() {
        guard let openClaw else { return }
        guard openClawSettings.enabled else {
            problems.set(.openClawURL, nil)
            return openClaw.stop()
        }
        guard let url = openClawSettings.url() else {
            return problems.set(.openClawURL, "OpenClaw gateway URL must be ws://127.0.0.1:<port> (a gateway on this Mac)")
        }
        problems.set(.openClawURL, nil)
        openClaw.start(url: url, token: openClawSettings.token())
    }

    private static let wifiPortKey = "wifiPort"
    static let learnerFile = URL.applicationSupportDirectory.appending(path: "OnAir/feedback.json")

    func revoke(_ device: Device) {
        do {
            try router?.revoke(device.keyId)
            problems.set(.revoke, nil)
        } catch {
            problems.set(.revoke, "Could not remove \(device.name): \(error)")
        }
    }
}

@main
struct OnAirHostApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var host: Host
    @State private var windowPolicy: WindowPolicy

    init() {
        // Before anything reads its settings.
        Self.adoptSettingsFromWatchClaw()
        let host = Host()
        let policy = WindowPolicy(settings: host.feedSettings)
        // Menu bar only until the main window opens (Info.plist's LSUIElement keeps launch at
        // login from flashing a Dock icon; the policy flips at runtime).
        policy.applyAtLaunch()
        _host = State(initialValue: host)
        _windowPolicy = State(initialValue: policy)
        // Before any scene: Siri can launch the app in the background to run "Ask OnAir".
        AppDependencyManager.shared.add(dependency: host)
    }

    /// Settings kept under the app's earlier name (WatchClaw: APNs IDs, OpenClaw URL, the last
    /// Wi‑Fi port…), copied once. Existing values win, and it runs only once.
    private static func adoptSettingsFromWatchClaw(into defaults: UserDefaults = .standard) {
        let done = "adoptedWatchClawSettings"
        guard !defaults.bool(forKey: done),
              let earlier = defaults.persistentDomain(forName: "com.alannguyen.watchclaw.host")
        else { return }
        for (key, value) in earlier where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: done)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(host: host)
        } label: {
            MenuBarLabel(host: host, appDelegate: appDelegate)
        }
        .menuBarExtraStyle(.window)

        Window("OnAir", id: MainWindow.windowID) {
            MainWindow(host: host, state: host.windowState, policy: windowPolicy)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 900, height: 600)
        // Shown at launch only when OnAir doesn't stay in the menu bar; never restored.
        .defaultLaunchBehavior(host.feedSettings.keepInMenuBar ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .appSettings) {
                PreferencesCommand(state: host.windowState)
            }
        }
    }
}

/// Opening the app again while it runs (Spotlight, Finder, `open`) shows the main window, where
/// pairing is too. The menu bar icon is the only other way in, and macOS hides icons that don't fit
/// beside the notch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onReopen: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        onReopen?()
        return true
    }
}

/// The menu bar icon. It exists from launch, so it hands the app delegate a way to open the main window.
private struct MenuBarLabel: View {
    let host: Host
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: host.hub.pending.isEmpty ? "applewatch" : "applewatch.radiowaves.left.and.right")
            .onAppear {
                let open = {
                    openWindow(id: MainWindow.windowID)
                    NSApplication.shared.activate()
                }
                appDelegate.onReopen = open
                host.openMainWindow = open
            }
    }
}

/// Lets the local socket reach the feed, which is created after the socket server.
@MainActor
private final class Delivery {
    var feed: FeedEngine?
}
