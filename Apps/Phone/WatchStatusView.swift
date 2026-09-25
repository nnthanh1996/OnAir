import SwiftUI
import WatchClawKit

/// The Watch tab: the pairing screen while the watch has no Mac, otherwise the watch's status.
struct PairTab: View {
    let bridge: WatchBridge
    @State private var pairingAnotherMac = false

    var body: some View {
        if let snapshot = bridge.watch, snapshot.mac != nil, !pairingAnotherMac {
            WatchStatusView(snapshot: snapshot, live: bridge.watchAppOpen) { pairingAnotherMac = true }
        } else {
            PairingView(bridge: bridge)
                .overlay(alignment: .topLeading) {
                    if pairingAnotherMac {
                        Button("Cancel") { pairingAnotherMac = false }.padding()
                    }
                }
                // Once the watch reports a (new) Mac, show its status again.
                .onChange(of: bridge.watch?.mac) { _, mac in if mac != nil { pairingAnotherMac = false } }
        }
    }
}

/// Which Mac the watch is paired with, how it's connected, and the questions waiting on it.
struct WatchStatusView: View {
    let snapshot: WatchSnapshot
    /// The watch app is running, so this is current rather than last known.
    let live: Bool
    let pairAnother: () -> Void

    var body: some View {
        NavigationStack {
            // Refresh countdowns and drop expired questions without waiting for the watch.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let waiting = snapshot.pending.filter { $0.expiresAt > context.date }
                List {
                    if let mac = snapshot.mac {
                        Section("Paired Mac") {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mac.name).font(.headline)
                                    Text("Key \(mac.fingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "laptopcomputer").foregroundStyle(.orange)
                            }
                        }
                    }

                    Section {
                        ConnectionRow(connection: snapshot.connection)
                    } header: {
                        Text("Connection")
                    } footer: {
                        if !live {
                            Text("As of \(snapshot.updatedAt, style: .relative) ago. Open watchClaw on your watch for live status.")
                        }
                    }

                    Section {
                        if waiting.isEmpty {
                            Text("Nothing waiting").foregroundStyle(.secondary)
                        }
                        ForEach(waiting) { QuestionRow(question: $0) }
                    } header: {
                        Text(waiting.isEmpty ? "Waiting for your answer" : "Waiting for your answer (\(waiting.count))")
                    } footer: {
                        if !waiting.isEmpty { Text("Answer them on your watch.") }
                    }

                    Section {
                        Button("Pair with a different Mac", systemImage: "arrow.triangle.2.circlepath", action: pairAnother)
                    }
                }
            }
            .navigationTitle("Your Watch")
        }
    }
}

private struct ConnectionRow: View {
    let connection: WatchSnapshot.Connection

    var body: some View {
        let (color, title, detail) = describe
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var describe: (Color, String, String?) {
        switch connection {
        case .connected(let kind): (.green, "Connected", "over \(kind.rawValue)")
        case .connecting: (.yellow, "Connecting…", nil)
        case .pairing: (.orange, "Pairing…", "Approve this watch on your Mac")
        case .offline(let reason): (.red, "Not connected", reason)
        case .unpaired: (.gray, "Not paired", nil)
        }
    }
}

private struct QuestionRow: View {
    let question: WatchSnapshot.PendingQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(question.title).font(.body.weight(.semibold)).lineLimit(2)
            HStack(spacing: 6) {
                Text(question.from)
                if question.risk != .low {
                    Text(question.risk == .high ? "HIGH RISK" : "MEDIUM RISK")
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(question.risk == .high ? Color.red.opacity(0.2) : Color.orange.opacity(0.2)))
                }
                Spacer()
                Text(question.expiresAt, style: .timer).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
