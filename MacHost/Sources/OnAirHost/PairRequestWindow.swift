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
            let panel = PairRequestPanel.make(PairRequest(pairing: pairing))
            panel.delegate = self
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

/// Feeds the pairing state (who's asking, when it times out) to the design.
private struct PairRequest: View {
    let pairing: Pairing

    var body: some View {
        PairRequestView(deviceName: pairing.awaitingApproval ?? "Apple Watch",
                        role: pairing.awaitingRole ?? .legacyDefault,
                        deadline: pairing.approvalExpiresAt,
                        decide: pairing.decide)
    }
}
