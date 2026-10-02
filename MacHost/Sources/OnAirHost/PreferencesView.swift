import AppKit
import HostCore
import OnAirKit
import SwiftUI

/// OnAir's preferences: one scrolling form.
private extension View {
    /// Glass rows for a Form section, so the sky shows through instead of grey slabs.
    func glassRows() -> some View { listRowBackground(Color.white.opacity(0.32)) }
}

struct PreferencesView: View {
    let host: Host

    var body: some View {
        Form {
            ListenToSection(host: host)
            SmartRankingSection(host: host)
            GeneralSection(settings: host.feedSettings)
            Section("Advanced") {}
            VoiceSection(settings: host.agentSettings)
            OpenClawSection(host: host)
            WakeUpKeySection(host: host, settings: host.pushSettings)
            PermissionsSection(permissions: host.permissions)
            AboutSection(host: host)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
    }
}

private struct ListenToSection: View {
    let host: Host

    var body: some View {
        @Bindable var settings = host.feedSettings
        let permissions = host.permissions
        Section {
            Toggle("Mac apps", isOn: $settings.macAppsEnabled)
            Toggle("Terminal", isOn: $settings.terminalEnabled)
            Toggle("Claude Code", isOn: $settings.claudeCodeEnabled)
            Toggle("Other agents", isOn: $settings.otherAgentsEnabled)
            if permissions.statuses[.fullDiskAccess] != .allowed {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield").font(.title3).foregroundStyle(.orange)
                    Text("OnAir needs Full Disk Access to read your Mac's notifications.")
                    Spacer()
                    Button("Open Settings…") { Task { await permissions.request(.fullDiskAccess) } }
                }
            }
        } header: {
            Text("Listen to").foregroundStyle(Color(red: 0.09, green: 0.15, blue: 0.24))
        } footer: {
            Text("Approvals always come through. Terminal and Claude Code are on by default.")
        }
        .glassRows()
        if settings.macAppsEnabled {
            let apps = PreferencesRules.appList(
                seen: host.feed.seenBundleIDs, disabled: settings.disabledApps,
                name: { SourceApps.resolve(bundleID: $0)?.name })
            Section {
                if apps.isEmpty {
                    Text("Apps show here once they send a notification.").foregroundStyle(.secondary)
                }
                ForEach(apps) { app in
                    Toggle(isOn: Binding(get: { app.enabled },
                                         set: { settings.setApp(app.bundleID, enabled: $0) })) {
                        Label {
                            Text(app.name)
                        } icon: {
                            AppRowIcon(bundleID: app.bundleID)
                        }
                    }
                }
            } header: {
                Text("Mac apps").foregroundStyle(Color(red: 0.09, green: 0.15, blue: 0.24))
            }
            .glassRows()
        }
    }
}

private struct AppRowIcon: View {
    let bundleID: String

    var body: some View {
        if let data = SourceApps.resolve(bundleID: bundleID)?.icon, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 20, height: 20)
        } else {
            Image(systemName: "app").frame(width: 20, height: 20)
        }
    }
}

private struct SmartRankingSection: View {
    let host: Host
    @State private var confirmReset = false
    // Asked once: a fresh instance only reads the system's availability.
    private let modelAvailable = FoundationModelsRanking().isAvailable

    var body: some View {
        @Bindable var settings = host.feedSettings
        let learner = host.learner
        Section {
            Toggle("Use Apple's on-device model", isOn: $settings.smartRankingEnabled)
                .disabled(!modelAvailable)
            if !modelAvailable {
                Text("Apple Intelligence isn't available on this Mac, so OnAir ranks with rules and what it has learned.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Learn from my choices", isOn: $settings.learningEnabled)
            Button("Reset learning…") { confirmReset = true }
                .confirmationDialog("Reset what OnAir has learned?", isPresented: $confirmReset) {
                    Button("Reset Learning", role: .destructive) { learner.reset() }
                } message: {
                    Text("OnAir forgets which senders you mark important and starts over.")
                }
            Text(PreferencesRules.rankingStatus(modelStatus: host.feed.modelStatus,
                                                learningEnabled: settings.learningEnabled,
                                                learnedEvents: learner.eventCount,
                                                problem: learner.lastProblem))
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Smart ranking").foregroundStyle(Color(red: 0.09, green: 0.15, blue: 0.24))
        }
        .glassRows()
    }
}

private struct GeneralSection: View {
    @Bindable var settings: FeedSettings
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Section {
            Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: { setLogin($0) }))
            if let loginError {
                Label(loginError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            Toggle("Keep running in the menu bar", isOn: $settings.keepInMenuBar)
        } header: {
            Text("General").foregroundStyle(Color(red: 0.09, green: 0.15, blue: 0.24))
        } footer: {
            Text("When off, closing this window quits OnAir.")
        }
        .glassRows()
        .onAppear { openAtLogin = LoginItem.isEnabled }
    }

    private func setLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = nil
        } catch {
            loginError = "Couldn't \(on ? "turn on" : "turn off") Open at login: \(error.localizedDescription)"
        }
        openAtLogin = LoginItem.isEnabled
    }
}
