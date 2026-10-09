import Foundation

extension VoiceTurn {
    /// A voice turn over `session`, the device's link to its Mac (watch and iPhone alike).
    /// The owner still calls `connectionLost()` from its own status hook.
    public convenience init(session: MacSession, budgets: Budgets = .standard) {
        self.init(
            send: { try await session.send($0) },
            isPaired: { session.mac != nil },
            waitUntilConnected: { await session.waitUntilConnected(timeout: $0) },
            budgets: budgets
        )
    }
}
