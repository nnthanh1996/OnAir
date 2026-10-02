import AppKit
import HostCore
import OnAirKit
import SwiftUI

/// Which pane the main window shows. Shared with the ⌘, command, which selects Preferences.
@MainActor @Observable
final class MainWindowState {
    var pane: MainWindow.Pane? = .approvals
}

/// Flips the Dock icon with the main window: a regular app while it's open, back to the menu
/// bar (or quit, when OnAir doesn't stay in the menu bar) once it closes.
@MainActor
final class WindowPolicy {
    private let settings: FeedSettings

    init(settings: FeedSettings) {
        self.settings = settings
    }

    /// Before any window: menu bar only when OnAir keeps running there.
    func applyAtLaunch() {
        if WindowPolicyRules.atLaunch(keepInMenuBar: settings.keepInMenuBar) == .accessory {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    func windowDidAppear() {
        NSApplication.shared.setActivationPolicy(WindowPolicyRules.whileWindowOpen == .regular ? .regular : .accessory)
        NSApplication.shared.activate()
    }

    func windowDidClose() {
        switch WindowPolicyRules.afterClose(keepInMenuBar: settings.keepInMenuBar) {
        case .accessory: NSApplication.shared.setActivationPolicy(.accessory)
        case .terminate: NSApplication.shared.terminate(nil)
        }
    }
}

/// OnAir's main window: a sidebar of panes over the Cloudy sky.
struct MainWindow: View {
    static let windowID = "main"
    typealias Pane = MainWindowPane

    let host: Host
    @Bindable var state: MainWindowState
    let policy: WindowPolicy

    var body: some View {
        ZStack {
            SkyBackdrop(SkyStyle(theme: .cloudy, state: .listening))
            NavigationSplitView {
                List(Pane.allCases, selection: $state.pane) { pane in
                    Label(pane.title, systemImage: pane.symbol).tag(pane)
                }
                .scrollContentBackground(.hidden)
                .safeAreaInset(edge: .bottom) { statusChip }
                .background(.ultraThinMaterial)
                .navigationSplitViewColumnWidth(210)
            } detail: {
                detail
                    .scrollContentBackground(.hidden)
                    .navigationTitle((state.pane ?? .approvals).title)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .onAppear { policy.windowDidAppear() }
        .onDisappear { policy.windowDidClose() }
    }

    @ViewBuilder
    private var detail: some View {
        switch state.pane ?? .approvals {
        case .approvals: ApprovalsView(host: host)
        case .devices: DevicesView(host: host)
        case .activity: ActivityView(host: host)
        case .preferences: PreferencesPlaceholder(host: host)
        }
    }

    private var statusChip: some View {
        let connected = host.router?.connected ?? [:]
        return HStack(spacing: 6) {
            Circle().fill(connected.isEmpty ? Color.gray : Color.green).frame(width: 7, height: 7)
            Text(ConnectionSummary.chip(connected: connected, role: host.registry.role(for:)))
                .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: .capsule)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The ⌘, menu item: opens the main window on Preferences.
struct PreferencesCommand: View {
    let state: MainWindowState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let key = MainWindow.Pane.preferences.keyEquivalent {
            Button("Preferences…") {
                state.pane = .preferences
                openWindow(id: MainWindow.windowID)
                NSApplication.shared.activate()
            }
            .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        }
    }
}

/// Stand-in for the Preferences form: the existing settings sections as tabs, plus the menu-bar
/// switch the window policy reads.
private struct PreferencesPlaceholder: View {
    let host: Host

    var body: some View {
        @Bindable var settings = host.feedSettings
        TabView {
            Form {
                Section {
                    Toggle("Keep running in the menu bar", isOn: $settings.keepInMenuBar)
                } footer: {
                    Text("When off, closing this window quits OnAir.")
                }
            }
            .tabItem { Text("General") }
            ForEach(SettingsSection.allCases.filter { $0 != .watches }) { section in
                SettingsSectionContent(host: host, section: section)
                    .tabItem { Text(section.title) }
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

/// A rounded pane of glass for content on the sky.
struct GlassCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
