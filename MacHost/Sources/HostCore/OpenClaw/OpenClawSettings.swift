import Foundation
import Observation
import Security

/// Where the local OpenClaw gateway is and how to authenticate. The gateway token (from
/// `gateway.auth.token` in ~/.openclaw/openclaw.json) is kept in the Keychain.
@MainActor @Observable
public final class OpenClawSettings {
    public var enabled: Bool { didSet { defaults.set(enabled, forKey: "openclaw.enabled") } }
    public var gatewayURL: String { didSet { defaults.set(gatewayURL, forKey: "openclaw.url") } }
    public private(set) var hasToken: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychainService: String

    public init(defaults: UserDefaults = .standard, keychainService: String = "watchClaw.openclaw.token") {
        self.defaults = defaults
        self.keychainService = keychainService
        enabled = defaults.bool(forKey: "openclaw.enabled")
        gatewayURL = defaults.string(forKey: "openclaw.url") ?? "ws://127.0.0.1:18789"
        hasToken = false
        hasToken = token() != nil
    }

    /// The gateway URL if it is a ws(s) URL on this Mac.
    public func url() -> URL? {
        guard let url = URL(string: gatewayURL.trimmingCharacters(in: .whitespaces)),
              ["ws", "wss"].contains(url.scheme?.lowercased()), let host = url.host(), AgentSettings.isLoopback(host)
        else { return nil }
        return url
    }

    public func token() -> String? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecReturnData: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores the token (an empty string removes it).
    public func setToken(_ token: String) throws {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService]
        SecItemDelete(base as CFDictionary)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            var item = base
            item[kSecValueData] = Data(token.utf8)
            item[kSecAttrLabel] = "watchClaw OpenClaw gateway token"
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw IdentityError.keychain(status) }
        }
        hasToken = !token.isEmpty
    }
}
