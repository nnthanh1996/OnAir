import Foundation
import Observation
import Security

/// Where the local OpenClaw gateway is and how to authenticate. The gateway token (from
/// `gateway.auth.token` in ~/.openclaw/openclaw.json) is kept in the Keychain (`SecretStore`).
@MainActor @Observable
public final class OpenClawSettings {
    public var enabled: Bool { didSet { defaults.set(enabled, forKey: "openclaw.enabled") } }
    public var gatewayURL: String { didSet { defaults.set(gatewayURL, forKey: "openclaw.url") } }
    public private(set) var hasToken = false

    @ObservationIgnored private let defaults: UserDefaults
    /// Set once the Keychain is unlocked; holds the token.
    @ObservationIgnored private var store: SecretStore?
    @ObservationIgnored private var cachedToken: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "openclaw.enabled")
        gatewayURL = defaults.string(forKey: "openclaw.url") ?? "ws://127.0.0.1:18789"
    }

    /// Takes the token from the unlocked secrets; `setToken` saves through `store`.
    public func use(_ secrets: Secrets, store: SecretStore) {
        self.store = store
        cachedToken = secrets.openClawToken
        hasToken = cachedToken != nil
    }

    /// The gateway URL if it is a ws(s) URL on this Mac.
    public func url() -> URL? {
        guard let url = URL(string: gatewayURL.trimmingCharacters(in: .whitespaces)),
              ["ws", "wss"].contains(url.scheme?.lowercased()), let host = url.host(), AgentSettings.isLoopback(host)
        else { return nil }
        return url
    }

    public func token() -> String? {
        cachedToken
    }

    /// Stores the token (an empty string removes it).
    public func setToken(_ token: String) async throws {
        guard let store else { throw IdentityError.keychain(errSecNotAvailable) }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        try await store.update { $0.openClawToken = token.isEmpty ? nil : token }
        cachedToken = token.isEmpty ? nil : token
        hasToken = cachedToken != nil
    }
}
