import AppIntents
import AVFoundation
import AVKit
import SwiftUI
import UserNotifications
import OnAirKit
import WatchKit

@main
struct OnAirApp: App {
    @WKApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model: WatchModel
    @State private var phoneLink: PhoneLink
    @State private var themes: ThemeStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = WatchModel()
        let phoneLink = PhoneLink()
        let themes = ThemeStore()
        phoneLink.model = model
        phoneLink.themes = themes
        themes.onChoose = { [phoneLink] id in phoneLink.sendChosenTheme(id) }
        phoneLink.activate()
        _model = State(initialValue: model)
        _phoneLink = State(initialValue: phoneLink)
        _themes = State(initialValue: themes)
        // For Siri's "Ask OnAir", which can run before any window.
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: themes)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, themes: themes)
                .environment(\.watchTheme, themes.theme)
                .fontDesign(themes.theme.font.design)
                .task {
                    appDelegate.model = model
                    #if DEBUG
                    // Pairing without the iPhone app (e.g. a lone watch simulator):
                    //   xcrun simctl launch <watch> com.alannguyen.onair.watch -pairURL 'onair://pair?d=…'
                    if let link = UserDefaults.standard.string(forKey: "pairURL"), let url = URL(string: link) {
                        await model.pair(with: url)
                    }
                    #endif
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // watchOS suspends background apps and their sockets; reconnect when we're back.
            switch phase {
            case .active: model.connect()
            // Not while Siri is mid-request: it runs us in the background and needs the link.
            case .background: if !model.voice.isActive { model.disconnect() }
            default: break
            }
        }
    }
}

/// One screen at a time, in the Liquid Glass look: a failed choice, the sent confirmation, the
/// waiting questions (one page each), or the connection status. The glow behind says what's
/// going on (see `Mood`).
struct ContentView: View {
    let model: WatchModel
    let themes: ThemeStore
    @Environment(\.watchTheme) private var theme
    @State private var pickingTheme = false

    var body: some View {
        let mood = model.mood
        let style = skyStyle(mood: mood)
        ZStack {
            // A shallow cloud bank: the text and options own the screen, the clouds only the very
            // bottom (and less still under a question's options).
            SkyBackdrop(style, cloudDepth: model.prompts.isEmpty ? 0.5 : 0.3)
                .animation(.easeInOut(duration: 0.6), value: style)
            ClockHider()
            if let failed = model.failedChoice {
                NotSentScreen(label: failed.option.label,
                              retry: { Task { await model.retryFailedChoice() } },
                              dismiss: model.dismissFailedChoice)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            } else if let sent = model.justSent {
                SentScreen(label: sent)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if !model.prompts.isEmpty {
                PromptPager(prompts: model.prompts) { option, prompt in
                    Task { await model.choose(option, for: prompt) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                VStack(spacing: 0) {
                    StatusScreen(mood: mood, app: model.lastApp, title: statusTitle, detail: statusDetail)
                        .contentShape(Rectangle())
                        .onLongPressGesture { pickingTheme = true }
                        .accessibilityAction(named: "Themes") { pickingTheme = true }
                }
                .padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .fullScreenCover(isPresented: $pickingTheme) {
            ThemesPicker(themes: themes) { pickingTheme = false }
        }
        .environment(\.skyStyle, style)
        .animation(.easeInOut(duration: 0.35), value: mood)
        .animation(.easeInOut(duration: 0.3), value: model.failedChoice)
        .animation(.easeInOut(duration: 0.35), value: model.prompts.first?.id)
        .task {
            while !Task.isCancelled {
                model.pruneExpired()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The sky for what's on screen: a storm for a failed choice, then the theme's sky for the
    /// screen (sent, question, or the connection's mood).
    private func skyStyle(mood: Mood) -> SkyStyle {
        if model.failedChoice != nil { return .storm }
        if model.justSent != nil { return SkyStyle(theme: theme, state: .sent) }
        if !model.prompts.isEmpty { return SkyStyle(theme: theme, state: .question) }
        return SkyStyle(theme: theme, state: mood.skyState)
    }

    private var statusTitle: String {
        switch model.status {
        case .unpaired: "Not paired"
        case .pairing: "Pairing…"
        case .connecting, .offline: "Not connected"
        case .connected: model.thinking ? "Thinking…" : model.agentWorking ? "Working…" : "Listening"
        }
    }

    /// A hint for the state; while unpaired, pairing or offline, the pairing progress or error instead.
    /// While connected, a recent result (e.g. what a Siri request did), which clears itself,
    /// else how to ask.
    private var statusDetail: String? {
        switch model.status {
        case .unpaired: model.banner ?? "Pair from OnAir on your Mac"
        case .pairing: model.banner
        case .connecting: "Reaching your Mac…"
        // A failed pairing with a new Mac says why, even while the old Mac is being retried.
        case .offline(let reason): model.banner ?? reason
        case .connected: model.banner ?? (model.thinking || model.agentWorking ? nil : "Say “Hey Siri, ask OnAir”")
        }
    }
}

/// Push registration. The Mac sends a content-free "a decision is waiting" alert when this
/// app isn't connected; tapping it opens the app, which reconnects and syncs the prompt.
@MainActor
final class AppDelegate: NSObject, WKApplicationDelegate {
    /// Set once the UI is up; a token that arrived earlier is handed over then.
    weak var model: WatchModel? {
        didSet { if let token, let model { model.setPushToken(token) } }
    }
    private var token: Data?

    func applicationDidFinishLaunching() {
        // Provisional: no permission prompt. The Mac's "a decision is waiting" wake-ups arrive
        // quietly in Notification Center; the first one offers "Deliver Prominently", which
        // turns on alerts and sound in one tap. (watchOS never allows alerting without consent.)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional]) { _, _ in }
        WKApplication.shared().registerForRemoteNotifications()
    }

    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        token = deviceToken
        model?.setPushToken(deviceToken)
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        // No push token (e.g. no aps-environment entitlement): decisions still arrive while the app is open.
    }
}

/// watchOS has no API to hide the clock, but hides it while a VideoPlayer is on screen.
/// An empty, invisible player gets that side effect.
private struct ClockHider: View {
    @State private var player = AVPlayer()

    var body: some View {
        VideoPlayer(player: player)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .ignoresSafeArea()
    }
}
