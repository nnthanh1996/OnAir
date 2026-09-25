import AVFoundation
import AVKit
import SwiftUI
import UserNotifications
import WatchClawKit
import WatchKit

@main
struct WatchClawApp: App {
    @WKApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = WatchModel()
    @State private var phoneLink = PhoneLink()
    @State private var themes = ThemeStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .environment(\.watchTheme, themes.theme)
                .fontDesign(themes.theme.font.design)
                .task {
                    appDelegate.model = model
                    phoneLink.model = model
                    phoneLink.themes = themes
                    phoneLink.activate()
                    #if DEBUG
                    // Pairing without the iPhone app (e.g. a lone watch simulator):
                    //   xcrun simctl launch <watch> com.alannguyen.watchclaw.watch -pairURL 'watchclaw://pair?d=…'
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
            case .background: model.disconnect()
            default: break
            }
        }
    }
}

/// One full-bleed color screen at a time: the sent confirmation, the oldest waiting question,
/// or the connection status. The color says what's going on (see `Mood`).
struct ContentView: View {
    let model: WatchModel
    @Environment(\.watchTheme) private var theme
    @State private var askingByVoice = false

    var body: some View {
        let mood = model.mood
        ZStack {
            theme.screen(mood).background.color.ignoresSafeArea()
            ClockHider()
            if let sent = model.justSent {
                SentScreen(label: sent)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if let prompt = model.prompts.first {
                PromptScreen(prompt: prompt, count: model.prompts.count) { option in
                    Task { await model.choose(option, for: prompt) }
                }
                .id(prompt.id) // a new question starts with the first option focused
                .background(theme.colors.question.background.color.ignoresSafeArea())
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                StatusScreen(mood: mood, app: model.lastApp, title: statusTitle, detail: statusDetail)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if case .connected = model.status { askCap(mood: mood) }
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .transition(.opacity)
            }
        }
        .fullScreenCover(isPresented: $askingByVoice) {
            VoiceScreen(model: model) { askingByVoice = false }
        }
        .animation(.easeInOut(duration: 0.35), value: mood)
        .animation(.easeInOut(duration: 0.35), value: model.prompts.first?.id)
        .task {
            while !Task.isCancelled {
                model.pruneExpired()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// "Ask your Mac…" as the screen's bottom cap; opens the voice screen. Disabled while the Mac thinks.
    private func askCap(mood: Mood) -> some View {
        let colors = theme.screen(mood)
        return CapButton(title: model.thinking ? "Thinking…" : "Ask your Mac…", systemImage: "mic.fill",
                         fill: colors.cap.color, foreground: colors.foreground.color) { askingByVoice = true }
            .disabled(model.thinking)
    }

    private var statusTitle: String {
        switch model.status {
        case .unpaired: "Not paired"
        case .pairing: "Pairing…"
        case .connecting, .offline: "Not connected"
        case .connected: model.thinking ? "Thinking…" : model.agentWorking ? "Working…" : "Listening"
        }
    }

    /// A hint for the state; while unpaired or pairing, the pairing progress or error instead.
    /// While connected, a recent result (e.g. what a voice request did), which clears itself.
    private var statusDetail: String? {
        switch model.status {
        case .unpaired: model.banner ?? "Pair from watchClaw on your Mac"
        case .pairing: model.banner
        case .connecting: "Reaching your Mac…"
        case .offline(let reason): reason
        case .connected: model.banner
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
