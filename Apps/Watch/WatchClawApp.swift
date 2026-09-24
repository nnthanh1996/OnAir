import SwiftUI
import UserNotifications
import WatchClawKit
import WatchKit

@main
struct WatchClawApp: App {
    @WKApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = WatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task {
                    appDelegate.model = model
                    #if DEBUG
                    // Simulator pairing until the iPhone app exists (step 6):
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

struct ContentView: View {
    let model: WatchModel

    var body: some View {
        NavigationStack {
            List {
                StatusRow(status: model.status, banner: model.banner)
                if model.status == .unpaired {
                    Text("Pair from watchClaw on your Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if model.prompts.isEmpty {
                    Text("No pending decisions").foregroundStyle(.secondary)
                }
                ForEach(model.prompts) { prompt in
                    PromptCard(prompt: prompt) { option in
                        Task { await model.choose(option, for: prompt) }
                    }
                }
            }
            .navigationTitle("watchClaw")
        }
        .task {
            while !Task.isCancelled {
                model.pruneExpired()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct StatusRow: View {
    let status: WatchModel.Status
    let banner: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).foregroundStyle(color)
            if let banner { Text(banner).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var title: String {
        switch status {
        case .unpaired: "Not paired"
        case .pairing: "Pairing…"
        case .connecting: "Connecting…"
        case .connected(let kind): "Connected · \(kind.rawValue)"
        case .offline(let reason): reason
        }
    }

    private var symbol: String {
        switch status {
        case .connected: "checkmark.circle.fill"
        case .unpaired: "link.badge.plus"
        case .pairing, .connecting: "arrow.triangle.2.circlepath"
        case .offline: "wifi.slash"
        }
    }

    private var color: Color {
        switch status {
        case .connected: .green
        case .offline: .orange
        default: .secondary
        }
    }
}

struct PromptCard: View {
    let prompt: Prompt
    let choose: (Option) -> Void
    @State private var confirming: Option?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(prompt.title).font(.headline)
                Spacer()
                Text(prompt.expiresAt, style: .timer).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let body = prompt.body { Text(body).font(.footnote) }
            Text(prompt.risk == .high ? "\(prompt.source) · high risk" : prompt.source)
                .font(.caption2).foregroundStyle(prompt.risk == .high ? .red : .secondary)
            ForEach(Array(prompt.options.enumerated()), id: \.element.id) { index, option in
                Button(option.label) {
                    // High-risk prompts need a second, deliberate tap.
                    if prompt.risk == .high { confirming = option } else { choose(option) }
                }
                // An explicit style is essential: with the default style, a tap anywhere in a List
                // row fires *every* button in it, i.e. all options at once.
                .buttonStyle(.bordered)
                .tint(index == 0 ? .accentColor : .gray)
            }
        }
        .padding(.vertical, 4)
        .confirmationDialog(
            "Confirm “\(confirming?.label ?? "")”?", isPresented: .constant(confirming != nil), titleVisibility: .visible
        ) {
            Button(confirming?.label ?? "", role: .destructive) {
                if let option = confirming { choose(option) }
                confirming = nil
            }
            Button("Cancel", role: .cancel) { confirming = nil }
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
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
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
