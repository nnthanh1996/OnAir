import SwiftUI
import WatchClawKit

/// The Watch tab: the pairing screen while the watch has no Mac, otherwise the watch's status.
struct PairTab: View {
    let bridge: WatchBridge
    /// The theme both devices use, for the live watch picture and the glow.
    @Environment(\.watchTheme) private var theme
    @State private var pairingAnotherMac = false

    var body: some View {
        if let snapshot = bridge.watch, snapshot.mac != nil, !pairingAnotherMac {
            WatchStatusView(snapshot: snapshot, live: bridge.watchAppOpen, theme: theme) { pairingAnotherMac = true }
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

/// Which Mac the watch is paired with, how it's connected, and the questions waiting on it:
/// a glass card with a picture of the watch's current screen, then the questions as glass rows.
struct WatchStatusView: View {
    let snapshot: WatchSnapshot
    /// The watch app is running, so this is current rather than last known.
    let live: Bool
    let theme: WatchTheme
    let pairAnother: () -> Void

    var body: some View {
        NavigationStack {
            // Refresh countdowns and drop expired questions without waiting for the watch.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let waiting = snapshot.pending.filter { $0.expiresAt > context.date }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        watchCard(waiting: waiting.count)
                        if !live {
                            Text("As of \(snapshot.updatedAt, style: .relative) ago. Open watchClaw on your watch for live status.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                        }

                        Text(waiting.isEmpty ? "WAITING FOR YOUR ANSWER" : "WAITING FOR YOUR ANSWER · \(waiting.count)")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.top, 8)
                        VStack(spacing: 0) {
                            if waiting.isEmpty {
                                Text("Nothing waiting").foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                            ForEach(Array(waiting.enumerated()), id: \.element.id) { index, question in
                                if index > 0 { Divider().padding(.leading, 60) }
                                QuestionRow(question: question)
                            }
                        }
                        .padding(.vertical, 4)
                        .glassEffect(.regular, in: .rect(cornerRadius: 26))
                        if !waiting.isEmpty {
                            Text("Answer them on your watch.").font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: pairAnother) {
                    Label("Pair with a different Mac", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
            .background(Backdrop(glow: theme.accent, center: UnitPoint(x: 0.15, y: 0.05)))
            .navigationTitle("Your Watch")
        }
    }

    /// The watch's current screen, its connection and its Mac.
    private func watchCard(waiting: Int) -> some View {
        let connected = if case .connected = snapshot.connection { true } else { false }
        return HStack(spacing: 16) {
            MiniWatch(theme: theme,
                      label: !connected ? "Not connected" : waiting > 0 ? "\(waiting) waiting" : "Listening",
                      glow: connected ? nil : Color(white: 0.35))
            VStack(alignment: .leading, spacing: 10) {
                ConnectionRow(connection: snapshot.connection)
                Divider()
                if let mac = snapshot.mac {
                    Label(mac.name, systemImage: "laptopcomputer")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("Key \(mac.fingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .glassCard()
    }
}

private struct ConnectionRow: View {
    let connection: WatchSnapshot.Connection

    var body: some View {
        let (color, title, detail) = describe
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9).shadow(color: color.opacity(0.7), radius: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).lineLimit(1)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var describe: (Color, String, String?) {
        switch connection {
        case .connected(let kind): (.green, "Connected", kind.rawValue)
        case .connecting: (.yellow, "Connecting…", nil)
        case .pairing: (.orange, "Pairing…", "Approve on your Mac")
        case .offline(let reason): (.red, "Not connected", reason)
        case .unpaired: (.gray, "Not paired", nil)
        }
    }
}

/// One waiting question: who asked (as a glass tile with its initial), the question, its risk,
/// and the time left.
private struct QuestionRow: View {
    let question: WatchSnapshot.PendingQuestion
    @Environment(\.watchTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            Text(question.from.prefix(1).uppercased())
                .font(.headline)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(theme.accent.opacity(0.5)), in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(question.title).font(.body.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    Text(question.from).font(.caption).foregroundStyle(.secondary)
                    if question.risk != .low {
                        Text(question.risk == .high ? "HIGH RISK" : "MEDIUM RISK")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(question.risk == .high ? .red : .orange)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill((question.risk == .high ? Color.red : .orange).opacity(0.22)))
                    }
                }
            }
            Spacer(minLength: 0)
            Text(question.expiresAt, style: .timer)
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
