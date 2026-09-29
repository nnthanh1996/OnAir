import SwiftUI
import UIKit
import WatchClawKit

/// The iPhone app gets the Mac's pairing code onto the watch and chooses the watch's theme.
/// Pairing codes arrive by the in-app scanner, the Camera app (via the watchclaw:// link), or
/// paste; themes by `.watchclawtheme` files or watchclaw://theme links.
@main
struct WatchClawPhoneApp: App {
    @State private var bridge = WatchBridge()
    @State private var library = ThemeLibrary()
    @State private var tab = Tab.pair
    @State private var themeProblem: String?

    enum Tab { case pair, themes }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                PairTab(bridge: bridge)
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
            .preferredColorScheme(.dark) // the Liquid Glass look is built on dark, like the watch
            .task {
                library.onSelect = { bridge.sendTheme($0) }
                bridge.onThemeChosen = { library.select($0) } // the watch's own picker chose one
                bridge.activate()
                bridge.sendTheme(library.selected)
                bridge.sendLibrary(library.all)
            }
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
            return bridge.send(url.absoluteString)
        }
        tab = .themes
        do {
            library.select(try library.install(themeData).id)
        } catch {
            themeProblem = error.localizedDescription
        }
    }
}

/// How to pair: the watch in a glass disc, the three steps on a glass card, and the two ways
/// to hand the Mac's pairing code to the watch. The latest attempt's status shows under the steps.
struct PairingView: View {
    let bridge: WatchBridge
    @State private var scanning = false
    @Environment(\.watchTheme) private var theme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "applewatch")
                        .font(.system(size: 50, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 116, height: 116)
                        .glassEffect(.clear.tint(.white.opacity(0.12)), in: .circle)
                        .padding(.top, 24)

                    VStack(spacing: 8) {
                        Text("Pair your Apple Watch").font(.title.bold())
                        Text("Connect it to watchClaw on your Mac. You approve the pairing there.")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)

                    VStack(spacing: 0) {
                        step(1, "Open watchClaw on your Mac")
                        Divider().padding(.leading, 54)
                        step(2, "Click **Pair a device…** in the menu bar")
                        Divider().padding(.leading, 54)
                        step(3, "Scan the code it shows")
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))

                    StatusView(status: bridge.status)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) { actions }
            .background(Backdrop(glow: theme.accent))
            .sheet(isPresented: $scanning) {
                QRScanner { link in
                    scanning = false
                    bridge.send(link)
                }
                .ignoresSafeArea()
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Text("\(number)")
                .font(.subheadline.bold())
                .foregroundStyle(theme.accent)
                .frame(width: 26, height: 26)
                .background(theme.accent.opacity(0.22), in: .circle)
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
                bridge.send(UIPasteboard.general.string ?? "")
            } label: {
                Label("Paste a pairing link", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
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
            message("clock.fill", .orange, Text("Queued. Open watchClaw on your watch, then click **Approve** on your Mac."))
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
