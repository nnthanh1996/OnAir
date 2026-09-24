import AppKit
import HostCore
import SwiftUI
import WatchClawKit

@MainActor @Observable
final class Host {
    let hub = PromptHub()
    var serverError: String?
    @ObservationIgnored private let server: LocalSocketServer

    init() {
        NSApplication.shared.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        server = LocalSocketServer(hub: hub)
        Task { [server] in
            do { try await server.start() } catch { serverError = "Local socket failed: \(error)" }
        }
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
            if let error = host.serverError ?? lastError {
                Text(error).foregroundStyle(.red).font(.caption)
            }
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
