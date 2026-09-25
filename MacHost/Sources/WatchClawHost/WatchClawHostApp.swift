import AppKit
import CoreImage.CIFilterBuiltins
import HostCore
import SwiftUI
import WatchClawKit

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    let activity = AgentActivity()
    let registry = DeviceRegistry()
    private(set) var pairing: Pairing?
    var errors: [String] = []
    /// Present once the identity loaded; shown in the menu when Bluetooth can't serve.
    private(set) var bluetooth: BLETransport?
    let pushSettings = PushSettings()
    let agentSettings = AgentSettings()
    let openClawSettings = OpenClawSettings()
    /// Operator connection to a local OpenClaw gateway (approvals bridge, optional voice brain).
    private(set) var openClaw: OpenClawGateway?
    private(set) var pushNotifier: PushNotifier?
    @ObservationIgnored private let localSocket: LocalSocketServer
    @ObservationIgnored private var router: SessionRouter?
    @ObservationIgnored private var wifi: WiFiTransport?

    init() {
        NSApplication.shared.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        localSocket = LocalSocketServer(hub: hub, activity: activity)
        Task { [localSocket] in
            do { try await localSocket.start() } catch { errors.append("Local socket failed: \(error)") }
        }
        do {
            let identity = try Identity.loadOrCreate()
            let pairing = Pairing(identity: identity, port: WiFiTransport.defaultPort)
            let router = SessionRouter(
                identity: identity, hub: hub, activity: activity, registry: registry, pairing: pairing
            )
            let wifi = WiFiTransport(router: router, identity: identity)
            let bluetooth = BLETransport(router: router, identity: identity)
            self.pairing = pairing
            self.router = router
            self.wifi = wifi
            self.bluetooth = bluetooth
            let settings = pushSettings
            let pushNotifier = PushNotifier(hub: hub, registry: registry, router: router,
                                            credentials: { settings.credentials() })
            self.pushNotifier = pushNotifier
            // Voice requests: on-device model proposes, the watch approves, the Mac runs it.
            // The backend is read per request, so changing it in the menu applies to the next one.
            let agentSettings = agentSettings
            let agent = Agent(hub: hub, propose: { request, shortcuts in
                guard case .planner(let backend) = try await MainActor.run(body: { try agentSettings.brain() }) else {
                    throw AgentSettings.Problem.invalidURL // unreachable: OpenClaw requests are routed below
                }
                return try await backend.propose(request, shortcuts: shortcuts)
            })
            do {
                openClaw = OpenClawGateway(hub: hub, identity: try OpenClawIdentity.loadOrCreate())
            } catch {
                errors.append("Could not create the OpenClaw device key: \(error)")
            }
            router.askHandler = { [weak self] text in
                if agentSettings.kind == .openClaw {
                    guard let openClaw = self?.openClaw else { return (false, "OpenClaw isn't set up on this Mac") }
                    return await openClaw.ask(text)
                }
                return await agent.handle(text)
            }
            applyOpenClawSettings()
            router.start()
            pushNotifier.start()
            bluetooth.start()
            Task {
                do { try await wifi.start() } catch { errors.append("Wi‑Fi listener failed: \(error)") }
            }
        } catch {
            errors.append("Could not load the Mac's identity from the Keychain: \(error)")
        }
    }

    /// Connects to (or disconnects from) OpenClaw per the current settings.
    func applyOpenClawSettings() {
        guard let openClaw else { return }
        guard openClawSettings.enabled else { return openClaw.stop() }
        guard let url = openClawSettings.url() else {
            return errors.append("OpenClaw gateway URL must be ws://127.0.0.1:<port> (a gateway on this Mac)")
        }
        openClaw.start(url: url, token: openClawSettings.token())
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
            HStack {
                Text("watchClaw").font(.headline)
                if host.activity.isWorking { Text("· agent working").foregroundStyle(.secondary) }
            }
            ForEach(host.errors + [lastError, host.bluetooth?.problem, host.pushNotifier?.lastError].compactMap { $0 },
                    id: \.self) { error in
                Text(error).foregroundStyle(.red).font(.caption)
            }
            if let pairing = host.pairing {
                PairingSection(pairing: pairing)
            }
            DevicesSection(host: host)
            PushSection(settings: host.pushSettings)
            AgentSection(settings: host.agentSettings)
            OpenClawSection(host: host)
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

/// APNs setup, so the Mac can wake the watch when its app isn't open.
struct PushSection: View {
    @Bindable var settings: PushSettings
    @State private var importError: String?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Team ID", text: $settings.teamId)
                TextField("Key ID", text: $settings.keyId)
                Toggle("Sandbox (apps installed from Xcode)", isOn: $settings.sandbox)
                HStack {
                    Button(settings.hasKey ? "Replace .p8 key…" : "Import .p8 key…", action: importKey)
                    if settings.hasKey { Label("Key in Keychain", systemImage: "key.fill").font(.caption) }
                }
                if let importError { Text(importError).font(.caption).foregroundStyle(.red) }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.top, 4)
        } label: {
            Label(settings.credentials() == nil ? "Push notifications: not set up" : "Push notifications: ready",
                  systemImage: "bell")
        }
    }

    private func importKey() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "p8") ?? .data]
        panel.message = "Choose the APNs key (AuthKey_XXXXXXXXXX.p8) from your Apple Developer account"
        NSApplication.shared.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.importKey(from: url)
            importError = nil
        } catch {
            importError = "Not a valid APNs key: \(error.localizedDescription)"
        }
    }
}

/// Which model turns voice requests into plans.
struct AgentSection: View {
    @Bindable var settings: AgentSettings

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Model", selection: $settings.kind) {
                    Text("Apple Intelligence (on-device)").tag(AgentSettings.Kind.appleIntelligence)
                    Text("Local model server").tag(AgentSettings.Kind.local)
                    Text("OpenClaw agent").tag(AgentSettings.Kind.openClaw)
                }
                .labelsHidden()
                if settings.kind == .local {
                    TextField("Server URL (Ollama :11434, LM Studio :1234)", text: $settings.baseURL)
                    TextField("Model name, e.g. qwen3:4b", text: $settings.model)
                    Toggle("Allow a server on another machine", isOn: $settings.allowNonLocalServer)
                }
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.top, 4)
        } label: {
            Label(label, systemImage: "waveform")
        }
    }

    private var label: String {
        switch settings.kind {
        case .appleIntelligence: "Voice model: Apple Intelligence"
        case .local: "Voice model: \(settings.model.isEmpty ? "local" : settings.model)"
        case .openClaw: "Voice model: OpenClaw"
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

/// Local OpenClaw gateway: its exec approvals go to the watch.
struct OpenClawSection: View {
    let host: Host
    @State private var tokenDraft = ""

    var body: some View {
        @Bindable var settings = host.openClawSettings
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Send OpenClaw approvals to the watch", isOn: $settings.enabled)
                    .onChange(of: settings.enabled) { host.applyOpenClawSettings() }
                TextField("Gateway URL", text: $settings.gatewayURL)
                SecureField(settings.hasToken ? "Token saved (paste to replace)" : "Gateway token (gateway.auth.token)", text: $tokenDraft)
                HStack {
                    Button("Save & reconnect") {
                        if !tokenDraft.isEmpty { try? settings.setToken(tokenDraft) }
                        tokenDraft = ""
                        host.applyOpenClawSettings()
                    }
                    if settings.hasToken {
                        Button("Forget token") {
                            try? settings.setToken("")
                            host.applyOpenClawSettings()
                        }
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.top, 4)
        } label: {
            Label(status, systemImage: "terminal")
        }
    }

    private var status: String {
        switch host.openClaw?.state {
        case .connected: "OpenClaw: connected"
        case .connecting: "OpenClaw: connecting…"
        case .failed(let reason): "OpenClaw: \(reason)"
        case .off, nil: "OpenClaw: off"
        }
    }
}

