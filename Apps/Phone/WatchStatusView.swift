import SwiftUI
import OnAirKit

/// The Watch tab: the pairing screen while the watch has no Mac (or pairing was asked for),
/// otherwise the watch's status.
struct PairTab: View {
    let bridge: WatchBridge
    let model: PhoneModel
    /// Pairing asked for while the watch already has a Mac (another Mac, or this iPhone).
    @Binding var pairingAnotherMac: Bool
    /// The theme both devices use, for the live watch picture and the glow.
    @Environment(\.watchTheme) private var theme

    var body: some View {
        if let snapshot = bridge.pairedWatch, !pairingAnotherMac {
            WatchStatusView(snapshot: snapshot, live: bridge.watchAppOpen, theme: theme,
                            reconnectState: bridge.reconnectState, reconnect: bridge.reconnect,
                            pairAnother: { pairingAnotherMac = true }, unpair: bridge.unpair)
        } else {
            PairingView(bridge: bridge, model: model)
                .overlay(alignment: .topLeading) {
                    if pairingAnotherMac && bridge.pairedWatch != nil {
                        Button("Cancel") { pairingAnotherMac = false }.padding()
                    }
                }
                // Once the watch reports a (new) Mac, show its status again.
                .onChange(of: bridge.watch?.mac) { _, mac in if mac != nil { pairingAnotherMac = false } }
                // This iPhone just paired and the watch already has a Mac: back to its status.
                .onChange(of: model.isPaired) { _, paired in
                    if paired, bridge.pairedWatch != nil { pairingAnotherMac = false }
                }
        }
    }
}

/// Which Mac the watch is paired with, how it's connected, and the questions waiting on it,
/// all centered on the sky: the live sign and the airplane window at the top, then the Mac and
/// the waiting questions as panes of cabin glass. Swipe the Mac's pane to reconnect or unpair.
struct WatchStatusView: View {
    let snapshot: WatchSnapshot
    /// The watch app is running, so this is current rather than last known.
    let live: Bool
    let theme: WatchTheme
    /// A reconnect asked for from here, shown instead of the watch's status while it runs.
    let reconnectState: WatchBridge.Reconnect
    /// Asks the watch to reconnect to its Mac now.
    let reconnect: () -> Void
    let pairAnother: () -> Void
    /// Unpairs the watch from its Mac, after the user confirms.
    let unpair: () -> Void
    @State private var confirmingUnpair = false

    private var connected: Bool {
        if case .connected = snapshot.connection { true } else { false }
    }

    var body: some View {
        SkyScreen(theme: theme, state: connected ? .listening : .offline) {
            // Drop expired questions without waiting for the watch: redrawn as each one expires
            // rather than every second (the countdowns tick by themselves).
            TimelineView(.explicit(snapshot.pending.map(\.expiresAt))) { _ in
                let now = Date.now
                let waiting = snapshot.pending.filter { $0.expiresAt > now }
                // A list, for the swipe action; rows are transparent so the sky shows.
                List {
                    row { hero(waiting: waiting.count) }
                    if let mac = snapshot.mac {
                        row { macCard(mac) }
                            // A full swipe reconnects; Unpair stays a deliberate second button.
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(action: reconnect) {
                                    Label("Reconnect", systemImage: "arrow.clockwise")
                                }
                                .tint(.blue)
                                .disabled(reconnectState == .reconnecting)
                                Button { confirmingUnpair = true } label: {
                                    Label("Unpair", systemImage: "applewatch.slash")
                                }
                                .tint(.red)
                            }
                    }
                    row {
                        Text(waiting.isEmpty ? "WAITING FOR YOUR ANSWER" : "WAITING FOR YOUR ANSWER · \(waiting.count)")
                            .font(.footnote.weight(.semibold)).opacity(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 8)
                    }
                    row { queue(waiting) }
                    if !waiting.isEmpty {
                        row {
                            Text("Answer them on your watch.").font(.footnote).opacity(0.8)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .listRowSpacing(0)
            }
            // Inside the sky, so the button takes its glass and ink.
            .safeAreaInset(edge: .bottom) {
                Button(action: pairAnother) {
                    Label("Pair with a different Mac", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.cabinGlass)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
        }
        .alert("Unpair your watch?", isPresented: $confirmingUnpair) {
            Button("Unpair", role: .destructive, action: unpair)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your watch will forget \(snapshot.mac?.name ?? "this Mac") and stop receiving its questions. You can pair again any time.")
        }
    }

    /// A transparent list row with the screen's side margins.
    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
    }

    /// The live sign, the window, and what the watch is doing.
    private func hero(waiting: Int) -> some View {
        let (title, detail) = describe(waiting: waiting)
        return VStack(spacing: 16) {
            // On air only when that's true now: a snapshot from a closed watch app is last known.
            OnAirChip(live: connected && live)
            Porthole(width: 132) {}
            VStack(spacing: 4) {
                Text(title).font(.title.weight(.semibold))
                if let detail { Text(detail).font(.subheadline).opacity(0.85) }
                if !live {
                    // A clock time, like the Activity tab: a relative one ticks every second.
                    Text("As of \(snapshot.updatedAt, format: .dateTime.hour().minute()) · Open OnAir on your watch for live status")
                        .font(.footnote).opacity(0.75)
                        .padding(.top, 4)
                }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    private func describe(waiting: Int) -> (String, String?) {
        switch reconnectState {
        case .reconnecting: return ("Reconnecting…", "Reaching \(snapshot.mac?.name ?? "your Mac")")
        case .failed(let reason): return ("Couldn’t reconnect", reason)
        case .idle: break
        }
        return switch snapshot.connection {
        case .connected(let kind): (waiting > 0 ? "\(waiting) waiting" : "Listening", "Connected · \(kind.rawValue)")
        case .connecting: ("Connecting…", nil)
        case .pairing: ("Pairing…", "Approve on your Mac")
        case .offline(let reason): ("Not connected", reason)
        case .unpaired: ("Not paired", nil)
        }
    }

    private func macCard(_ mac: WatchSnapshot.PairedMac) -> some View {
        VStack(spacing: 5) {
            Image(systemName: theme.icons.mac.systemName).font(.title2)
            Text(mac.name).font(.headline).lineLimit(1)
            Text("Key \(mac.fingerprint)").font(.caption.monospaced()).opacity(0.75)
        }
        .glassCard()
        .shadow(color: .black.opacity(0.18), radius: 14, y: 8)
    }

    /// The waiting questions, or a clear sky.
    @ViewBuilder
    private func queue(_ waiting: [WatchSnapshot.PendingQuestion]) -> some View {
        if waiting.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "cloud.sun").font(.title2)
                Text("Nothing waiting").font(.headline)
                Text("Clear skies ahead").font(.footnote).opacity(0.8)
            }
            .glassCard()
        } else {
            VStack(spacing: 0) {
                ForEach(Array(waiting.enumerated()), id: \.element.id) { index, question in
                    if index > 0 { Divider().overlay(.white.opacity(0.2)).padding(.horizontal, 16) }
                    QuestionRow(question: question)
                }
            }
            .padding(.vertical, 4)
            .cabinGlass(in: .rect(cornerRadius: 28))
        }
    }
}

/// One waiting question: what it asks, who asked, its risk and the time left, centered.
private struct QuestionRow: View {
    let question: WatchSnapshot.PendingQuestion

    var body: some View {
        VStack(spacing: 5) {
            Text(question.title).font(.headline).lineLimit(2)
            HStack(spacing: 6) {
                Text(question.from).font(.caption).opacity(0.8)
                if question.risk != .low {
                    Text(question.risk == .high ? "HIGH RISK" : "MEDIUM RISK")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(question.risk == .high ? Color.red : .orange)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill((question.risk == .high ? Color.red : .orange).opacity(0.22)))
                }
                Text(question.expiresAt, style: .timer)
                    .font(.caption.monospacedDigit()).opacity(0.8)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
