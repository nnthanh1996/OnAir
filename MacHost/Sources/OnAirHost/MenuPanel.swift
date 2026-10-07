import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import SwiftUI
import OnAirKit

/// The menu-bar panel: which watches are connected, pairing, and questions waiting for an
/// answer. Everything else lives in the main window.
struct MenuPanel: View {
    let host: Host
    @Environment(\.openWindow) private var openWindow
    @State private var answerError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            let problems = host.errors + [answerError, host.bluetooth?.problem, host.pushNotifier?.lastError].compactMap { $0 }
            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { problem in
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HostPairingCard(host: host)

            DevicesList(host: host, compact: true)

            if !host.hub.pending.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Waiting for an answer")
                    ForEach(host.hub.pending) { prompt in
                        PromptRow(prompt: prompt) { option in
                            do {
                                _ = try host.hub.answer(promptId: prompt.id, optionId: option.id)
                                answerError = nil
                            } catch {
                                answerError = "Answer not accepted: \(error)"
                            }
                        }
                    }
                }
            }

            Divider()
            HStack {
                Button("Open OnAir", systemImage: "macwindow") { openMainWindow() }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 10) {
            AppIconView(size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text("OnAir").font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            OnAirChip(live: (host.router?.connected.count ?? 0) > 0)
                .environment(\.skyStyle, SkyStyle(theme: .cloudy, state: .listening))
            if host.activity.isWorking {
                Label("Agent working", systemImage: "circle.hexagongrid.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var summary: String {
        let paired = host.registry.devices.count
        let online = host.router?.connected.count ?? 0
        switch (paired, online) {
        case (0, _): return "No watch paired"
        case (_, 0): return paired == 1 ? "1 watch paired, not connected" : "\(paired) watches paired, none connected"
        default: return online == 1 ? "1 watch connected" : "\(online) watches connected"
        }
    }

    private func openMainWindow() {
        openWindow(id: MainWindow.windowID)
        NSApplication.shared.activate()
    }
}

/// The app's own icon, from the bundle (the same one Finder and the Keychain dialog show).
struct AppIconView: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// Paired devices with a live connection dot. `compact` omits the role, last seen and Remove
/// buttons (menu panel).
struct DevicesList: View {
    let host: Host
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact { SectionTitle("Devices") }
            if host.registry.devices.isEmpty {
                Text("No device paired yet. Click Pair a device… and scan the code with OnAir on your iPhone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(host.registry.devices) { device in
                let link = host.router?.connected[device.keyId]
                let isPhone = device.role == .phone
                HStack(spacing: 10) {
                    Image(systemName: isPhone ? "iphone" : "applewatch")
                        .font(.title3)
                        .foregroundStyle(link == nil ? .secondary : Color.orange)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name.isEmpty ? (isPhone ? "Unnamed iPhone" : "Unnamed watch") : device.name)
                        HStack(spacing: 5) {
                            Circle().fill(link == nil ? Color.gray : Color.green).frame(width: 7, height: 7)
                            detail(device, link: link)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !compact {
                        Button("Remove", role: .destructive) { host.revoke(device) }
                            .buttonStyle(.glass)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// One line of text, so the dots sit evenly and a narrow card wraps it as a sentence.
    private func detail(_ device: Device, link: LinkKind?) -> Text {
        let state = Text(link.map { "Connected · \($0.rawValue)" } ?? "Not connected")
        guard !compact else { return state }
        let kind = device.role == .phone ? "iPhone" : "Watch"
        guard link == nil else { return Text("\(kind) · \(state)") }
        if let date = host.router?.lastSeen[device.keyId] {
            return Text("\(kind) · \(state) · last seen \(date, style: .relative) ago")
        }
        return Text("\(kind) · \(state) · not seen since OnAir started")
    }
}

/// Pairing, which first needs this Mac's key from the Keychain. The Keychain is read the
/// first time it's needed, so macOS asks for access here, when you pair, and says what to do.
struct HostPairingCard: View {
    let host: Host

    var body: some View {
        if let pairing = host.pairing {
            PairingCard(pairing: pairing, begin: { Task { await host.beginPairing() } })
        } else {
            VStack(alignment: .leading, spacing: 8) {
                switch host.keychain {
                case .waiting:
                    Label {
                        Text("Waiting for Keychain access. In the macOS dialog, enter your password and click **Always Allow**.")
                    } icon: {
                        ProgressView().controlSize(.small)
                    }
                    .font(.callout)
                case .failed(let reason):
                    Label(reason, systemImage: "key.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    pairButton
                case .notNeeded, .allowed:
                    pairButton
                }
            }
        }
    }

    private var pairButton: some View {
        Button {
            Task { await host.beginPairing() }
        } label: {
            Label("Pair a device…", systemImage: "plus.circle.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(.orange)
        .controlSize(.large)
    }
}

/// "Pair a device…", then the QR code to scan while pairing is open.
struct PairingCard: View {
    let pairing: Pairing
    /// Opens a pairing window once the host is ready to hand out a code.
    let begin: () -> Void

    var body: some View {
        if let offer = pairing.offer {
            VStack(spacing: 8) {
                if let qr = QRCode.image(for: offer.url.absoluteString) {
                    Image(nsImage: qr).interpolation(.none).resizable()
                        .frame(width: 180, height: 180)
                        .padding(8)
                        .background(.white, in: .rect(cornerRadius: 10))
                }
                Text("Scan with OnAir on your iPhone")
                    .font(.callout.weight(.medium))
                Text("Expires in \(Text(offer.expiresAt, style: .timer).monospacedDigit())")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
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
            .frame(maxWidth: .infinity)
            .padding(12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        } else if pairing.awaitingApproval != nil {
            Label(pairing.awaitingRole == .phone ? "An iPhone is waiting for your approval" : "A watch is waiting for your approval", systemImage: "hand.raised.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        } else {
            Button {
                begin()
            } label: {
                Label("Pair a device…", systemImage: "plus.circle.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)
        }
    }
}

struct PromptRow: View {
    let prompt: Prompt
    let choose: (Option) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(prompt.title).bold().lineLimit(2)
                Spacer()
                Text(prompt.expiresAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
            }
            if let body = prompt.body { Text(body).font(.callout).lineLimit(3) }
            Text("\(prompt.app?.name ?? prompt.source)\(prompt.risk == .low ? "" : " · \(prompt.risk.rawValue) risk")")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(prompt.options) { option in
                    Button(option.label) { choose(option) }
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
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
