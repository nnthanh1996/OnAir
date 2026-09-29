import AppKit
import HostCore
import Observation
import SwiftUI

/// Shows a floating "wants to pair" window whenever a device is waiting for approval, and
/// closes it when the request is decided (here, by timeout, or elsewhere).
@MainActor
final class PairRequestPresenter: NSObject, NSWindowDelegate {
    private let pairing: Pairing
    private var panel: NSPanel?

    init(pairing: Pairing) {
        self.pairing = pairing
        super.init()
        observe()
    }

    /// Re-arms Observation tracking after every change of `awaitingApproval`.
    private func observe() {
        withObservationTracking {
            _ = pairing.awaitingApproval
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.observe()
            }
        }
        update()
    }

    private func update() {
        if pairing.awaitingApproval != nil { show() } else { dismiss() }
    }

    private func show() {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 360),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.level = .floating
            // The app usually isn't active when a watch asks (macOS won't let a background app
            // take focus), and panels hide while their app is inactive by default.
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: PairRequestView(pairing: pairing))
            self.panel = panel
        }
        guard let panel else { return }
        panel.center()
        NSApplication.shared.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    private func dismiss() {
        panel?.orderOut(nil)
    }

    /// Closing the window is a "no".
    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if pairing.awaitingApproval != nil { pairing.decide(false) }
        }
    }
}

/// "Apple Watch wants to pair with this Mac": who's asking, a warning, a countdown, and the choice.
struct PairRequestView: View {
    let pairing: Pairing

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(.orange.gradient)
                    .frame(width: 88, height: 88)
                    .shadow(color: .orange.opacity(0.35), radius: 16, y: 6)
                Image(systemName: "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.top, 8)

            VStack(spacing: 6) {
                Text("Pair “\(pairing.awaitingApproval ?? "Apple Watch")”?")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                Text("This watch will get your Mac's questions and can answer them. Only approve a watch you are pairing right now.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let deadline = pairing.approvalExpiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(deadline.timeIntervalSince(context.date).rounded()))
                    Label("Automatically denied in \(seconds) s", systemImage: "timer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 12) {
                Button(role: .cancel) {
                    pairing.decide(false)
                } label: {
                    Text("Deny").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    pairing.decide(true)
                } label: {
                    Text("Approve").frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 380)
    }
}
