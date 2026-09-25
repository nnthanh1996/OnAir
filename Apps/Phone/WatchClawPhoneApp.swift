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
            .tint(.orange)
            .task {
                library.onSelect = { bridge.sendTheme($0) }
                bridge.activate()
                bridge.sendTheme(library.selected)
            }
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

struct PairingView: View {
    let bridge: WatchBridge
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 56))
                    .foregroundStyle(.orange)
                    .padding(.top, 32)

                VStack(spacing: 8) {
                    Text("Pair your Apple Watch with your Mac").font(.title2.bold())
                    Text("On your Mac, click the watchClaw menu-bar icon, then **Pair a device…**, and scan the code it shows.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                VStack(spacing: 12) {
                    Button {
                        scanning = true
                    } label: {
                        Label("Scan the QR code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!QRScanner.isAvailable)

                    Button {
                        bridge.send(UIPasteboard.general.string ?? "")
                    } label: {
                        Label("Paste a pairing link", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)

                StatusView(status: bridge.status)
                Spacer()
            }
            .padding(.horizontal, 24)
            .tint(.orange)
            .sheet(isPresented: $scanning) {
                QRScanner { link in
                    scanning = false
                    bridge.send(link)
                }
                .ignoresSafeArea()
            }
        }
    }
}

private struct StatusView: View {
    let status: WatchBridge.Status

    var body: some View {
        switch status {
        case .idle:
            EmptyView()
        case .sending:
            ProgressView("Sending to your watch…")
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}
