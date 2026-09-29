import AppKit
import HostCore
import SwiftUI
import WatchClawKit

/// watchClaw's settings, laid out like System Settings: a sidebar of sections, grouped forms.
struct SettingsView: View {
    static let windowID = "settings"

    let host: Host
    @State private var pane: Pane? = .watches

    enum Pane: String, CaseIterable, Identifiable {
        case watches, voice, openClaw, notifications, permissions, about
        var id: Self { self }

        var title: String {
            switch self {
            case .watches: "Watches"
            case .voice: "Voice Requests"
            case .openClaw: "OpenClaw"
            case .notifications: "Notifications"
            case .permissions: "Permissions"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .watches: "applewatch"
            case .voice: "waveform"
            case .openClaw: "terminal"
            case .notifications: "bell.badge"
            case .permissions: "hand.raised.fill"
            case .about: "info.circle"
            }
        }

        var tint: Color {
            switch self {
            case .watches: .orange
            case .voice: .purple
            case .openClaw: .gray
            case .notifications: .red
            case .permissions: .blue
            case .about: .gray
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { pane in
                Label {
                    Text(pane.title)
                } icon: {
                    Image(systemName: pane.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(pane.tint.gradient, in: .rect(cornerRadius: 5))
                }
                .tag(pane)
            }
            .navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                switch pane ?? .watches {
                case .watches: WatchesPane(host: host)
                case .voice: VoicePane(settings: host.agentSettings)
                case .openClaw: OpenClawPane(host: host)
                case .notifications: NotificationsPane(host: host, settings: host.pushSettings)
                case .permissions: PermissionsPane(permissions: host.permissions)
                case .about: AboutPane(host: host)
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .watches).title)
        }
        .frame(minWidth: 640, minHeight: 440)
    }
}

private struct WatchesPane: View {
    let host: Host

    var body: some View {
        Form {
            Section("Paired watches") {
                DevicesList(host: host)
            }
            Section {
                HostPairingCard(host: host)
            } footer: {
                Text("Scan the code with watchClaw on your iPhone, then approve the watch here on the Mac.")
            }
        }
    }
}

private struct VoicePane: View {
    @Bindable var settings: AgentSettings

    var body: some View {
        Form {
            Section {
                Picker("Model", selection: $settings.kind) {
                    Text("Apple Intelligence (on this Mac)").tag(AgentSettings.Kind.appleIntelligence)
                    Text("Local model server").tag(AgentSettings.Kind.local)
                    Text("OpenClaw agent").tag(AgentSettings.Kind.openClaw)
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text("Turns what you say on the watch into a plan. Nothing runs until you approve it on the watch.")
            }
            if settings.kind == .local {
                Section("Local model server") {
                    TextField("Server URL", text: $settings.baseURL, prompt: Text("http://127.0.0.1:11434"))
                    TextField("Model name", text: $settings.model, prompt: Text("qwen3:4b"))
                    Toggle("Allow a server on another machine", isOn: $settings.allowNonLocalServer)
                }
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
    }

    private var problem: String? {
        do {
            _ = try settings.brain()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private struct OpenClawPane: View {
    let host: Host
    @State private var tokenDraft = ""

    var body: some View {
        @Bindable var settings = host.openClawSettings
        Form {
            Section {
                Toggle("Send OpenClaw approvals to the watch", isOn: $settings.enabled)
                    .onChange(of: settings.enabled) { host.applyOpenClawSettings() }
                LabeledContent("Status") {
                    Label(status.text, systemImage: "circle.fill")
                        .labelStyle(StatusDotLabelStyle(color: status.color))
                }
            } footer: {
                Text("When OpenClaw wants to run a command, the watch asks you: Allow once, Always allow, or Deny.")
            }
            Section("Gateway") {
                TextField("Gateway URL", text: $settings.gatewayURL, prompt: Text("ws://127.0.0.1:18789"))
                SecureField("Token", text: $tokenDraft,
                            prompt: Text(settings.hasToken ? "Saved in Keychain (paste to replace)" : "gateway.auth.token"))
                HStack {
                    Spacer()
                    if settings.hasToken {
                        Button("Forget Token") {
                            Task {
                                guard await host.unlock() else { return }
                                try? await settings.setToken("")
                                host.applyOpenClawSettings()
                            }
                        }
                    }
                    Button("Save & Reconnect") {
                        let token = tokenDraft
                        tokenDraft = ""
                        Task {
                            // The token is kept in the Keychain, and the gateway needs this Mac's keys.
                            guard await host.unlock() else { return }
                            if !token.isEmpty { try? await settings.setToken(token) }
                            host.applyOpenClawSettings()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var status: (text: String, color: Color) {
        switch host.openClaw?.state {
        case .connected: ("Connected", .green)
        case .connecting: ("Connecting…", .yellow)
        case .failed(let reason): (reason, .red)
        case .off, nil: ("Off", .gray)
        }
    }
}

private struct NotificationsPane: View {
    let host: Host
    @Bindable var settings: PushSettings
    @State private var importError: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Questions while watchClaw is open") {
                    Text("Always on").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Paired watches get questions instantly, with a tap on the wrist, whenever watchClaw is open on them. Nothing to set up.")
            }
            Section {
                LabeledContent("Wake a closed watch app") {
                    Text(settings.credentials() == nil ? "Off" : "On").foregroundStyle(.secondary)
                }
                TextField("Team ID", text: $settings.teamId)
                TextField("Key ID", text: $settings.keyId)
                Toggle("Sandbox (apps installed from Xcode)", isOn: $settings.sandbox)
                HStack {
                    if settings.hasKey { Label("Key saved in Keychain", systemImage: "key.fill").foregroundStyle(.secondary) }
                    Spacer()
                    Button(settings.hasKey ? "Replace .p8 Key…" : "Import .p8 Key…", action: importKey)
                }
                if let importError { Text(importError).foregroundStyle(.red) }
            } header: {
                Text("Optional")
            } footer: {
                Text("Apple only delivers wake-ups from an app developer's Apple Push Notifications key, so this needs one from your Apple Developer account.")
            }
        }
    }

    private func importKey() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "p8") ?? .data]
        panel.message = "Choose the APNs key (AuthKey_XXXXXXXXXX.p8) from your Apple Developer account"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard await host.unlock() else {
                importError = "watchClaw needs Keychain access to save the key"
                return
            }
            do {
                try await settings.importKey(from: url)
                importError = nil
            } catch {
                importError = "Not a valid APNs key: \(error.localizedDescription)"
            }
        }
    }
}

private struct AboutPane: View {
    let host: Host

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AppIconView(size: 64)
                    Text("watchClaw").font(.title2.bold())
                }
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1")
                LabeledContent("This Mac's key") {
                    Text(host.macFingerprint ?? "—").font(.body.monospaced())
                }
            } footer: {
                Text("Watches and the iPhone app show this key to tell Macs apart.")
            }
            Section("Connections") {
                LabeledContent("Wi‑Fi", value: host.wifiPort.map { "Port \($0), TLS 1.3" } ?? "Not listening")
                LabeledContent("Bluetooth", value: host.bluetooth?.problem ?? "Available")
                LabeledContent("Command line") {
                    Text(LocalSocket.defaultPath).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }
}

private struct PermissionsPane: View {
    let permissions: Permissions
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Remembered after updates") {
                    Label(signing.text, systemImage: "circle.fill")
                        .labelStyle(StatusDotLabelStyle(color: signing.color))
                }
            } footer: {
                Text(signing.explanation)
            }

            Section {
                ForEach(Permissions.Item.allCases) { item in
                    row(item)
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("macOS asks for each of these once. Allow them here in one go, so watchClaw doesn't interrupt you later.")
            }

            Section {
                HStack {
                    Button("Refresh") { permissions.refresh() }
                    Spacer()
                    Button("Allow All Needed") {
                        busy = true
                        Task {
                            await permissions.requestAllMissing()
                            busy = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
            }
        }
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh() // e.g. back from System Settings
        }
    }

    private var signing: (text: String, color: Color, explanation: String) {
        switch permissions.signing {
        case .team(let team):
            ("Everything", .green,
             "Signed with your Apple Development certificate (team \(team)), so macOS remembers the Keychain and privacy answers when watchClaw is rebuilt.")
        case .localCertificate:
            ("Privacy only", .orange,
             "Privacy answers are remembered, but the Keychain asks for your password after each rebuild: it only trusts builds signed with an Apple Team ID. Add your Apple ID in Xcode › Settings › Accounts (free) to get an Apple Development certificate, then start watchClaw with run-host.sh again.")
        case .temporary:
            ("No", .red,
             "This build has a temporary signature, so macOS asks again after every rebuild. Start watchClaw with run-host.sh.")
        }
    }

    private func row(_ item: Permissions.Item) -> some View {
        let status = permissions.statuses[item] ?? .unknown("")
        return HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.blue.gradient, in: .rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(item.purpose).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            statusView(status)
            // The Keychain is asked through its own dialog (never System Settings); not while it's up.
            if status != .allowed, !(item == .keychain && permissions.keychainWaiting) {
                Button(status == .notAsked || item == .music || item == .keychain ? "Allow…" : "Open Settings…") {
                    Task { await permissions.request(item) }
                }
            }
        }
    }

    @ViewBuilder
    private func statusView(_ status: Permissions.Status) -> some View {
        switch status {
        case .allowed:
            Label("Allowed", systemImage: "circle.fill").labelStyle(StatusDotLabelStyle(color: .green))
        case .denied:
            Label("Not allowed", systemImage: "circle.fill").labelStyle(StatusDotLabelStyle(color: .red))
        case .notAsked:
            Label("Not asked yet", systemImage: "circle.fill").labelStyle(StatusDotLabelStyle(color: .orange))
        case .unknown(let hint):
            Label(hint.isEmpty ? "Unknown" : hint, systemImage: "circle.fill")
                .labelStyle(StatusDotLabelStyle(color: .gray))
                .font(.caption)
        }
    }
}

/// A colored dot followed by the label's title.
private struct StatusDotLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            configuration.title
        }
    }
}
