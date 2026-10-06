import AppIntents
import SwiftUI
import UIKit
import OnAirKit

/// The iPhone app pairs itself with the Mac (and hands the watch a code of its own, so one scan
/// pairs both), shows the Mac's activity feed, and chooses the watch's theme. Pairing codes
/// arrive by the in-app scanner, the Camera app (via the onair:// link), or paste; themes by
/// `.onairtheme` files or onair://theme links.
@main
struct OnAirPhoneApp: App {
    @State private var bridge: WatchBridge
    @State private var model: PhoneModel
    @State private var library: ThemeLibrary
    @State private var tab = Tab.pair
    @State private var themeProblem: String?
    @State private var pairingRequested = false
    @Environment(\.scenePhase) private var scenePhase

    enum Tab { case activity, pair, themes }

    init() {
        let bridge = WatchBridge()
        let library = ThemeLibrary()
        let model = PhoneModel(bridge: bridge)
        library.onSelect = { bridge.sendTheme($0) }
        bridge.onThemeChosen = { library.select($0) } // the watch's own picker chose one
        bridge.activate()
        _bridge = State(initialValue: bridge)
        _library = State(initialValue: library)
        _model = State(initialValue: model)
        // For Siri's "Ask OnAir", which can run before any window.
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: bridge)
        AppDependencyManager.shared.add(dependency: library)
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                ActivityTab(model: model, showPairing: {
                    pairingRequested = true
                    tab = .pair
                })
                .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
                .tag(Tab.activity)
                PairTab(bridge: bridge, model: model, pairingAnotherMac: $pairingRequested)
                    .tabItem { Label("Watch", systemImage: "applewatch.radiowaves.left.and.right") }
                    .tag(Tab.pair)
                ThemesView(library: library)
                    .tabItem { Label("Themes", systemImage: "paintpalette") }
                    .tag(Tab.themes)
            }
            // One theme for both devices: the one chosen here styles the watch and this app.
            .environment(\.watchTheme, library.selected)
            .tint(library.selected.accent)
            .fontDesign(library.selected.font.design)
            // White status bar and controls on a dark sky, dark ones on a pale theme like Paper.
            .preferredColorScheme(library.selected.sky(.listening).darkText ? .light : .dark)
            .task {
                bridge.sendTheme(library.selected)
                bridge.sendLibrary(library.all)
                // Open on the feed once this iPhone is paired with a Mac (or has one cached).
                if model.isPaired || !model.items.isEmpty { tab = .activity }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active: model.connect()
                // Not while Siri is mid-request: it runs us in the background and needs the link.
                case .background: if !model.voice.isActive { model.disconnect() }
                default: break
                }
            }
            // Pairing finished: show the feed rather than the pairing steps.
            .onChange(of: model.isPaired) { _, paired in if paired { tab = .activity } }
            .onChange(of: library.installed) { _, _ in bridge.sendLibrary(library.all) }
            .onOpenURL(perform: open)
            .alert("Couldn't install theme", isPresented: .constant(themeProblem != nil)) {
                Button("OK") { themeProblem = nil }
            } message: {
                Text(themeProblem ?? "")
            }
        }
    }

    /// Routes an opened link or file: pairing links to Pair, themes to Themes (installed and used).
    private func open(_ url: URL) {
        let themeData: Data?
        if url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            themeData = try? Data(contentsOf: url)
        } else {
            themeData = WatchTheme.data(fromLink: url)
        }
        guard let themeData else {
            tab = .pair
            pairingRequested = true
            Task { await model.pair(with: url) }
            return
        }
        tab = .themes
        do {
            library.select(try library.install(themeData).id)
        } catch {
            themeProblem = error.localizedDescription
        }
    }
}

/// How to pair: the watch in the airplane window against a dusk sky ("ready for boarding"),
/// the three steps on a pane of cabin glass, and the two ways to hand the Mac's pairing code
/// to the watch. The latest attempt's status shows under the steps.
struct PairingView: View {
    let bridge: WatchBridge
    let model: PhoneModel
    @State private var scanning = false
    @Environment(\.watchTheme) private var theme

    var body: some View {
        SkyScreen(theme: theme, state: .question) {
            ScrollView {
                VStack(spacing: 24) {
                    Porthole(width: 124) {
                        Image(systemName: "applewatch")
                            .font(.system(size: 44, weight: .medium))
                            .shadow(color: theme.accent.opacity(0.7), radius: 12)
                    }
                    .padding(.top, 32)

                    VStack(spacing: 8) {
                        Text(model.isPaired ? "Pair your watch" : "Pair with your Mac").font(.title.bold())
                        Text(model.isPaired
                             ? "This iPhone is connected. Scan the code again to connect your Apple Watch too. You approve it on your Mac."
                             : "One scan connects this iPhone and your Apple Watch to OnAir on your Mac. You approve each one there.")
                            .opacity(0.85)
                    }
                    .multilineTextAlignment(.center)

                    VStack(spacing: 0) {
                        step(1, "Open OnAir on your Mac")
                        Divider().overlay(.white.opacity(0.2)).padding(.leading, 54)
                        step(2, "Click **Pair a device…** in the menu bar")
                        Divider().overlay(.white.opacity(0.2)).padding(.leading, 54)
                        step(3, "Scan the code it shows")
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .cabinGlass(in: .rect(cornerRadius: 28))

                    PhoneStatusView(status: model.status, notice: model.notice)
                    StatusView(status: bridge.status)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) { actions } // inside the sky, for the glass and ink
        }
        .sheet(isPresented: $scanning) {
            QRScanner { link in
                scanning = false
                Task { await model.pair(withLink: link) }
            }
            .ignoresSafeArea()
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Text("\(number)")
                .font(.subheadline.bold())
                .frame(width: 26, height: 26)
                .background(.white.opacity(0.22), in: .circle)
            Text(text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button {
                scanning = true
            } label: {
                Label("Scan the QR code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    .foregroundStyle(theme.onAccent)
            }
            .buttonStyle(.glassProminent)
            .disabled(!QRScanner.isAvailable)

            Button {
                let link = UIPasteboard.general.string ?? ""
                Task { await model.pair(withLink: link) }
            } label: {
                Label("Paste a pairing link", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
            }
            .buttonStyle(.cabinGlass)
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }
}

/// The latest pairing attempt, as a glass card with a colored symbol.
private struct StatusView: View {
    let status: WatchBridge.Status

    var body: some View {
        switch status {
        case .idle:
            EmptyView()
        case .sending:
            ProgressView("Sending to your watch…").frame(maxWidth: .infinity).glassCard()
        case .delivered:
            message("checkmark.circle.fill", .green, Text("Sent to your watch. Now click **Approve** on your Mac."))
        case .queued:
            message("clock.fill", .orange, Text("Queued. Open OnAir on your watch, then click **Approve** on your Mac."))
        case .failed(let reason):
            message("exclamationmark.triangle.fill", .red, Text(verbatim: reason))
        }
    }

    private func message(_ symbol: String, _ color: Color, _ text: Text) -> some View {
        Label { text } icon: { Image(systemName: symbol).foregroundStyle(color) }
            .font(.callout)
            .glassCard()
    }
}

/// This iPhone's own pairing: waiting for approval, paired, or what went wrong.
private struct PhoneStatusView: View {
    let status: MacSession.Status
    let notice: String?

    var body: some View {
        if status == .pairing {
            ProgressView("Click **Approve** for this iPhone on your Mac…").frame(maxWidth: .infinity).glassCard()
        } else if let notice {
            Label { Text(verbatim: notice) } icon: { Image(systemName: "iphone").foregroundStyle(.orange) }
                .font(.callout)
                .glassCard()
        } else if case .connected = status {
            Label { Text("This iPhone is connected to your Mac.") } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(.callout)
            .glassCard()
        }
    }
}
