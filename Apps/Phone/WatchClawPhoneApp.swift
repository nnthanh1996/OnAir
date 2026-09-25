import SwiftUI
import UIKit

/// The iPhone app has one job: get the Mac's pairing code onto the watch.
/// Codes arrive by the in-app scanner, the Camera app (via the watchclaw:// link), or paste.
@main
struct WatchClawPhoneApp: App {
    @State private var bridge = WatchBridge()

    var body: some Scene {
        WindowGroup {
            PairingView(bridge: bridge)
                .task { bridge.activate() }
                .onOpenURL { bridge.send($0.absoluteString) }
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
