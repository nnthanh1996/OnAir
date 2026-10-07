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

    private static let style = SkyStyle(theme: .cloudy, state: .listening)
    @State private var windowVisible = true

    var body: some View {
        ZStack {
            // Drawn wider than the watch's 208 pt so clouds and sun keep their size on a big window.
            SkyBackdrop(Self.style, sceneWidth: 420)
                .environment(\.weatherPaused, !windowVisible)
                .background(WindowVisibility(visible: $windowVisible))
                .ignoresSafeArea()
            // Lifts the overcast so the glass reads light and the sun shows between the clouds.
            LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.2)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 224)
                    .padding(12)
                VStack(spacing: 4) {
                    Text((state.pane ?? .approvals).title)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(red: 0.09, green: 0.15, blue: 0.24))
                        .padding(.top, 28)
                    detail
                        .scrollContentBackground(.hidden)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.skyStyle, Self.style)
        // The sky is always a light Cloudy day: in Dark mode the system's white text and dark
        // controls would sit on pale glass. Applies to this window only, not the menu bar panel.
        .preferredColorScheme(.light)
        .frame(minWidth: 760, minHeight: 520)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar(removing: .title)
        .onAppear { policy.windowDidAppear() }
        .onDisappear { policy.windowDidClose() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "airplane").font(.title3.weight(.semibold))
                Text("OnAir").font(.system(.title3, design: .rounded, weight: .bold))
            }
            .foregroundStyle(Color(red: 0.12, green: 0.2, blue: 0.31))
            .padding(.horizontal, 12)
            .padding(.top, 44)
            .padding(.bottom, 14)
            ForEach(Pane.allCases) { pane in
                let selected = state.pane == pane
                Button { state.pane = pane } label: {
                    HStack(spacing: 10) {
                        Image(systemName: pane.symbol).frame(width: 22)
                        Text(pane.title).font(.system(.body, design: .rounded, weight: selected ? .semibold : .medium))
                        Spacer()
                        if pane == .approvals, !host.hub.pending.isEmpty {
                            Text("\(host.hub.pending.count)")
                                .font(.system(.caption, design: .rounded, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(.red, in: .capsule)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .contentShape(.rect(cornerRadius: 14))
                    .background(selected ? Color.white.opacity(0.42) : .clear, in: .rect(cornerRadius: 14))
                    .overlay { if selected { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.7)) } }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(red: 0.12, green: 0.2, blue: 0.31).opacity(selected ? 1 : 0.8))
            }
            Spacer()
            statusChip
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .skyGlass(in: .rect(cornerRadius: 26))
    }

    @ViewBuilder
    private var detail: some View {
        switch state.pane ?? .approvals {
        case .approvals: ApprovalsView(host: host)
        case .devices: DevicesView(host: host)
        case .activity: ActivityView(host: host)
        case .preferences: PreferencesView(host: host)
        }
    }

    private var statusChip: some View {
        let connected = host.router?.connected ?? [:]
        return HStack(spacing: 6) {
            Circle().fill(connected.isEmpty ? Color.gray : Color.green).frame(width: 7, height: 7)
            Text(ConnectionSummary.chip(connected: connected, role: host.registry.role(for:)))
                .font(.system(.caption, design: .rounded, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .skyGlass(in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Whether the window holding it shows on screen at all. A window behind others or on another
/// Space keeps redrawing its sky (and re-blurring the glass over it) unless something stops it.
private struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Tracker {
        Tracker { visible = $0 }
    }

    func updateNSView(_ view: Tracker, context: Context) {}

    final class Tracker: NSView {
        private let report: (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(report: @escaping (Bool) -> Void) {
            self.report = report
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            update()
        }

        private func update() {
            let visible = window?.occlusionState.contains(.visible) ?? false
            // Defer: this can run while SwiftUI is mid-update, where state must not change.
            DispatchQueue.main.async { [report] in report(visible) }
        }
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

/// A rounded pane of cabin glass for content on the sky.
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 14
    var radius: CGFloat = 22
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .skyGlass(in: .rect(cornerRadius: radius))
    }
}

/// A quiet empty state: a glyph on a glass disc, a rounded title and a line of help.
struct EmptyGlass: View {
    let title: String
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.primary)
                .frame(width: 72, height: 72)
                .skyGlass(in: .circle)
            Text(title).font(.system(.title2, design: .rounded, weight: .semibold))
            Text(message)
                .font(.system(.callout, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Light, clear glass for the Mac: the sky's own glass tint is a deep blue that turns grey on
    /// a wide window, so panes here are tinted white and let the sky show through.
    func skyGlass<S: InsettableShape>(in shape: S) -> some View {
        glassEffect(.clear.tint(.white.opacity(0.22)), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.45), lineWidth: 1))
    }
}
