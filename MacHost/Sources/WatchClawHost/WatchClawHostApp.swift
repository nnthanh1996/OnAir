import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import SwiftUI
import WatchClawKit

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    let registry = DeviceRegistry()
    private(set) var pairing: Pairing?
    var errors: [String] = []
    /// Present once the identity loaded; shown in the menu when Bluetooth can't serve.
    private(set) var bluetooth: BLETransport?
    @ObservationIgnored private let localSocket: LocalSocketServer
    @ObservationIgnored private var router: SessionRouter?
    @ObservationIgnored private var wifi: WiFiTransport?

    init() {
        NSApplication.shared.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        localSocket = LocalSocketServer(hub: hub)
        Task { [localSocket] in
            do { try await localSocket.start() } catch { errors.append("Local socket failed: \(error)") }
        }
        do {
            let identity = try Identity.loadOrCreate()
            let pairing = Pairing(identity: identity, port: WiFiTransport.defaultPort)
            let router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: pairing)
            let wifi = WiFiTransport(router: router, identity: identity)
            let bluetooth = BLETransport(router: router, identity: identity)
            self.pairing = pairing
            self.router = router
            self.wifi = wifi
            self.bluetooth = bluetooth
            router.start()
            bluetooth.start()
            Task {
                do { try await wifi.start() } catch { errors.append("Wi‑Fi listener failed: \(error)") }
            }
        } catch {
            errors.append("Could not load the Mac's identity from the Keychain: \(error)")
        }
    }

    func revoke(_ device: Device) {
        do { try router?.revoke(device.keyId) } catch { errors.append("Could not remove \(device.name): \(error)") }
    }
}

@main
struct WatchClawHostApp: App {
    @State private var host = Host()

    var body: some Scene {
        MenuBarExtra {
            DebugPanel(host: host)
        } label: {
            Image(systemName: host.hub.pending.isEmpty ? "applewatch" : "applewatch.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Stand-in for the watch until step 4: answer pending prompts from the Mac.
struct DebugPanel: View {
    let host: Host
    @State private var lastError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("watchClaw").font(.headline)
            ForEach(host.errors + [lastError, host.bluetooth?.problem].compactMap { $0 }, id: \.self) { error in
                Text(error).foregroundStyle(.red).font(.caption)
            }
            if let pairing = host.pairing {
                PairingSection(pairing: pairing)
            }
            DevicesSection(host: host)
            Divider()
            if host.hub.pending.isEmpty {
                Text("No pending prompts").foregroundStyle(.secondary)
            }
            ForEach(host.hub.pending) { prompt in
                PromptRow(prompt: prompt) { option in
                    do {
                        _ = try host.hub.answer(promptId: prompt.id, optionId: option.id)
                        lastError = nil
                    } catch {
                        lastError = "Answer rejected: \(error)"
                    }
                }
            }
            Divider()
            Button("Quit watchClaw") { NSApplication.shared.terminate(nil) }
        }
        .padding()
        .frame(width: 320)
    }
}

struct PromptRow: View {
    let prompt: Prompt
    let choose: (Option) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(prompt.title).bold()
                Spacer()
                Text(prompt.expiresAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
            }
            if let body = prompt.body { Text(body).font(.callout) }
            Text("\(prompt.source) · risk \(prompt.risk.rawValue)").font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(prompt.options) { option in
                    Button(option.label) { choose(option) }
                }
            }
        }
        .padding(8)
        .background(.quaternary, in: .rect(cornerRadius: 8))
    }
}

struct PairingSection: View {
    let pairing: Pairing

    var body: some View {
        if let deviceName = pairing.awaitingApproval {
            VStack(alignment: .leading, spacing: 6) {
                Text("“\(deviceName)” wants to pair").bold()
                Text("Only approve a device you just paired yourself.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Approve") { pairing.decide(true) }.keyboardShortcut(.defaultAction)
                    Button("Deny", role: .destructive) { pairing.decide(false) }
                }
            }
        } else if let offer = pairing.offer {
            VStack(spacing: 6) {
                if let qr = QRCode.image(for: offer.url.absoluteString) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 200, height: 200)
                }
                HStack {
                    Text("Scan with watchClaw on iPhone · \(Text(offer.expiresAt, style: .timer).monospacedDigit())")
                        .font(.caption)
                    Spacer()
                    #if DEBUG
                    // For pairing a Simulator watch, which can't scan the QR code.
                    Button("Copy link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(offer.url.absoluteString, forType: .string)
                    }
                    #endif
                    Button("Cancel") { pairing.end() }
                }
            }
        } else {
            Button("Pair a device…") { pairing.begin() }
        }
    }
}

struct DevicesSection: View {
    let host: Host

    var body: some View {
        if !host.registry.devices.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Paired devices").font(.subheadline).foregroundStyle(.secondary)
                ForEach(host.registry.devices) { device in
                    HStack {
                        Text(device.name.isEmpty ? "Unnamed device" : device.name)
                        Spacer()
                        Button("Remove", role: .destructive) { host.revoke(device) }
                    }
                }
            }
        }
    }
}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: output.extent.size)
    }
}
