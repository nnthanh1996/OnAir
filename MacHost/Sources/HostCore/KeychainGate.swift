import Foundation
import Observation
import Security

/// Reads this Mac's secrets from the Keychain once, which may wait on the macOS "allow access"
/// dialog. Concurrent callers share one attempt; a success is kept for good; after a failure,
/// calling again retries. `load` reads the secrets and starts whatever needs them.
@MainActor @Observable
public final class KeychainGate {
    /// Where the Keychain read stands, for the menu bar and Preferences › Permissions.
    public private(set) var access = KeychainAccess.notNeeded

    @ObservationIgnored private let load: @MainActor () async throws -> Void
    @ObservationIgnored private var attempt: Task<Bool, Never>?

    public init(load: @escaping @MainActor () async throws -> Void) {
        self.load = load
    }

    /// Loads the secrets (once) and returns whether they're available.
    @discardableResult
    public func unlock() async -> Bool {
        if let attempt { return await attempt.value }
        let attempt = Task { await run() }
        self.attempt = attempt
        let ok = await attempt.value
        if !ok { self.attempt = nil }
        return ok
    }

    private func run() async -> Bool {
        access = .waiting
        do {
            try await load()
            access = .allowed
            return true
        } catch {
            access = .failed(Self.message(for: error))
            return false
        }
    }

    /// What to tell the user when the Keychain read failed.
    public static func message(for error: Error) -> String {
        if case IdentityError.keychain(let status) = error, status == errSecAuthFailed || status == errSecUserCanceled {
            return "Keychain access was denied. OnAir needs it to keep this Mac's key."
        }
        return "Couldn't read the Keychain: \(error)"
    }
}
