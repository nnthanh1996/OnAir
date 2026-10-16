import AppIntents
import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import SwiftUI
import OnAirKit

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    let activity = AgentActivity()
    let registry = DeviceRegistry()
    /// Problems for the menu bar panel, one line per source; fixed ones clear.
    private(set) var problems = ProblemLog()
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
    /// The user's rule flows; only enabled ones run.
    let flowStore = FlowStore(url: Host.flowsFile)
    let flowGenerator: any FlowGenerator = FoundationModelsFlowGenerator()
    @ObservationIgnored private(set) lazy var flowRunner = FlowRunner(
        store: flowStore, states: FlowStateStore(url: Host.flowStateFile))
    /// The user's own recent answers, for "Answered before" (owner-only file, hashed keys).
    @ObservationIgnored private lazy var answerMemory = AnswerMemory(url: Host.flowAnswersFile)
    /// How often an app or sender showed up lately, for "Repeated" (memory only).
    @ObservationIgnored private lazy var repeatCounter = RepeatCounter()
    /// The one scheduler for state timers (hold release, remind, escalate, "Time passed").
    @ObservationIgnored private lazy var flowTimers = FlowTimers(runner: flowRunner)
    /// Turns the state a flow put an item in into effects (hold, mute, remember, remind, escalate).
    @ObservationIgnored private lazy var stateBehaviors = StateBehaviors(
        runner: flowRunner, feed: feed, memory: answerMemory,
        pending: { [hub] id in hub.pending.contains { FeedEngine.promptItemID($0.id) == id } },
        realert: { [hub] in hub.realert($0) },
        prompt: { [hub] id in hub.pending.first { $0.id == id } },
        answer: { [hub] id, option in _ = try? hub.answer(promptId: id, optionId: option) })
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
    /// Pairing, device sessions, push and the listeners; present once the Mac's key loaded.
    private(set) var services: DeviceServices?
    var pairing: Pairing? { services?.pairing }
    /// Shown in the menu when Bluetooth can't serve.
    var bluetooth: BLETransport? { services?.bluetooth }
    var pushNotifier: PushNotifier? { services?.pushNotifier }
    /// Device sessions; its `connected` map says which devices are online and how.
    var router: SessionRouter? { services?.router }
    /// The Wi‑Fi port watches connect to, once the listener is up.
    var wifiPort: UInt16? { services?.wifiPort }
    /// Short fingerprint of this Mac's key, as watches and the iPhone app show it.
    var macFingerprint: String? { services?.macFingerprint }
    /// Reads the Mac's secrets once, then starts serving devices.
    @ObservationIgnored private(set) lazy var keychainGate = KeychainGate { [weak self] in
        try await self?.loadSecretsAndStart()
    }
    /// Where the Keychain read stands (observed through the gate).
    var keychain: KeychainAccess { keychainGate.access }
    /// Keychain and privacy permissions, for the Preferences › Permissions section.
    @ObservationIgnored private(set) lazy var permissions = Permissions(
        keychain: { [weak self] in self?.keychain ?? .notNeeded },
        unlockKeychain: { [weak self] in await self?.unlock() },
        anyDeviceConnected: { [weak self] in !(self?.router?.connected.isEmpty ?? true) }
    )
    @ObservationIgnored private let secrets = SecretStore()
    /// `onair` and hooks reach the host here; notifications they post go into the feed.
    @ObservationIgnored private lazy var localSocket = LocalSocketServer(hub: hub, activity: activity) { [weak self] request, app in
        await self?.feed.notify(request, app: app)
    } agentFeed: { [weak self] in
        self?.feed.agentItems() ?? []
    }
    @ObservationIgnored private var pairRequests: PairRequestPresenter?

    init() {
        // The feed runs from launch, independent of pairing and the Keychain; it publishes
        // through the router only once that exists.
        feed.flowRunner = flowRunner
        flowRunner.counter = repeatCounter
        let macReader = MacPresenceReader()
        flowRunner.presence = { [weak self] in
            guard let self else { return FlowPresence() }
            let watch = self.router.map { router in
                FlowPresence.watchOnline(devices: self.registry.devices, isConnected: router.isConnected)
            }
            return FlowPresence(mac: macReader.read(), watchConnected: watch)
        }
        flowRunner.history = HostFlowHistory(counter: repeatCounter, memory: answerMemory)
        stateBehaviors.wire(timers: flowTimers)
        let gate = ApprovalFlowGate(runner: flowRunner)
        hub.interceptor = { gate.decide($0) }
        // Only answers the user gives reach this (never the interceptor's); see StateBehaviors.
        hub.onWatchAnswer = { [stateBehaviors] prompt, option in stateBehaviors.userAnswered(prompt, option: option) }
        flowStore.onChange = { [stateBehaviors] in stateBehaviors.flowChanged($0) }
        problems.set(.flows, flowStore.loadProblem)
        feed.start(hub: hub, activity: activity)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateBehaviors.quit() // held notifications go out as a digest, never lost
                self?.feed.stop()
            }
        }
        // Timers sleep with the Mac; catch up on whatever fell due meanwhile.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flowTimers.tick() }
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
        await keychainGate.unlock()
    }

    /// Unlocks if needed, then opens a pairing window.
    func beginPairing() async {
        guard await unlock() else { return }
        // A pairing code carries the Wi‑Fi port, so wait until the listener has bound one:
        // it may not be the saved port (another app can hold it).
        await services?.listened()
        pairing?.begin()
    }

    /// The gate's `load`: reads the secrets, then starts serving with the Mac's key.
    private func loadSecretsAndStart() async throws {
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
    }

    /// Starts pairing, device sessions, push and the Wi‑Fi/Bluetooth listeners with the Mac's key.
    private func start(with identity: Identity) {
        let settings = pushSettings
        let services = DeviceServices(
            identity: identity, hub: hub, activity: activity, registry: registry,
            feed: feed, voiceDesk: voiceDesk, pushCredentials: { settings.credentials() }
        )
        self.services = services
        pairRequests = PairRequestPresenter(pairing: services.pairing)
        applyOpenClawSettings()
        services.start()
        Task {
            if let result = await services.listened() { problems.set(.wifi, result.problem) }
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

    static let learnerFile = URL.applicationSupportDirectory.appending(path: "OnAir/feedback.json")
    static let flowsFile = URL.applicationSupportDirectory.appending(path: "OnAir/flows.json")
    static let flowStateFile = URL.applicationSupportDirectory.appending(path: "OnAir/flow-state.json")
    static let flowAnswersFile = URL.applicationSupportDirectory.appending(path: "OnAir/flow-answers.json")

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
