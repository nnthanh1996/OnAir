import CryptoKit
import Foundation
import Observation
import Security
import WatchClawKit

/// APNs configuration entered in the menu bar. IDs live in UserDefaults; the `.p8` private
/// key lives in the Keychain and never leaves this Mac.
@MainActor @Observable
public final class PushSettings {
    /// The watch app's bundle identifier, which APNs calls the topic.
    public nonisolated static let topic = "com.alannguyen.watchclaw.watch"

    public var teamId: String { didSet { defaults.set(teamId, forKey: "apns.teamId") } }
    public var keyId: String { didSet { defaults.set(keyId, forKey: "apns.keyId") } }
    /// Development (Xcode-installed) apps get sandbox tokens.
    public var sandbox: Bool { didSet { defaults.set(sandbox, forKey: "apns.sandbox") } }
    public private(set) var hasKey: Bool

    @ObservationIgnored private let defaults: UserDefaults
    private static let keychainService = "watchClaw.apns.key"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        teamId = defaults.string(forKey: "apns.teamId") ?? ""
        keyId = defaults.string(forKey: "apns.keyId") ?? ""
        sandbox = defaults.object(forKey: "apns.sandbox") as? Bool ?? true
        hasKey = (try? Self.readKey()) != nil
    }

    /// Complete credentials, or nil while anything is missing (then no pushes are sent).
    public func credentials() -> APNsCredentials? {
        let teamId = teamId.trimmingCharacters(in: .whitespaces)
        let keyId = keyId.trimmingCharacters(in: .whitespaces)
        guard !teamId.isEmpty, !keyId.isEmpty, let key = try? Self.readKey() else { return nil }
        return APNsCredentials(teamId: teamId, keyId: keyId, privateKey: key, topic: Self.topic, sandbox: sandbox)
    }

    /// Imports an `AuthKey_XXXXXXXXXX.p8` file into the Keychain. The key ID is taken from the
    /// file name when it follows Apple's naming.
    public func importKey(from url: URL) throws {
        let pem = try String(contentsOf: url, encoding: .utf8)
        _ = try P256.Signing.PrivateKey(pemRepresentation: pem) // validate before storing
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: Self.keychainService]
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData] = Data(pem.utf8)
        item[kSecAttrLabel] = "watchClaw APNs key"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw IdentityError.keychain(status) }
        hasKey = true
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasPrefix("AuthKey_") { keyId = String(name.dropFirst("AuthKey_".count)) }
    }

    private static func readKey() throws -> P256.Signing.PrivateKey? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService, kSecReturnData: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let pem = String(data: data, encoding: .utf8)
        else { return nil }
        return try P256.Signing.PrivateKey(pemRepresentation: pem)
    }
}

/// Wakes paired devices that aren't connected when a prompt is posted. Connected devices
/// already get the prompt live, so they are skipped.
@MainActor @Observable
public final class PushNotifier {
    /// Last delivery problem, for the menu bar.
    public private(set) var lastError: String?

    @ObservationIgnored private let hub: PromptHub
    @ObservationIgnored private let registry: DeviceRegistry
    @ObservationIgnored private let router: SessionRouter
    @ObservationIgnored private let credentials: @MainActor () -> APNsCredentials?
    @ObservationIgnored private let transport: APNsSender.Transport
    /// Reused while credentials are unchanged, so the provider token is reused too.
    @ObservationIgnored private var sender: (fingerprint: String, sender: APNsSender)?
    @ObservationIgnored private var events: Task<Void, Never>?

    public init(
        hub: PromptHub, registry: DeviceRegistry, router: SessionRouter,
        credentials: @escaping @MainActor () -> APNsCredentials?,
        transport: @escaping APNsSender.Transport = { try await URLSession.shared.data(for: $0) }
    ) {
        self.hub = hub
        self.registry = registry
        self.router = router
        self.credentials = credentials
        self.transport = transport
    }

    public func start() {
        guard events == nil else { return }
        let stream = hub.events()
        events = Task { [weak self] in
            for await event in stream {
                if case .posted(let prompt) = event { await self?.notify(prompt) }
            }
        }
    }

    public func stop() {
        events?.cancel()
        events = nil
    }

    /// Sends one wake-up per offline device with a push token; returns how many were sent.
    @discardableResult
    func notify(_ prompt: Prompt) async -> Int {
        guard let credentials = credentials() else { return 0 }
        let sender = sender(for: credentials)
        var sent = 0
        for device in registry.devices where !router.isConnected(device.keyId) {
            guard let token = device.apnsToken else { continue }
            do {
                switch try await sender.notifyDecisionWaiting(deviceToken: token, promptId: prompt.id, expiresAt: prompt.expiresAt) {
                case .sent:
                    sent += 1
                case .unregistered:
                    try? registry.setPushToken(nil, for: device.keyId)
                case .rejected(let status, let reason):
                    lastError = "Push to \(device.name) failed: \(status) \(reason)"
                }
            } catch {
                lastError = "Push to \(device.name) failed: \(error.localizedDescription)"
            }
        }
        if sent > 0 { lastError = nil }
        return sent
    }

    private func sender(for credentials: APNsCredentials) -> APNsSender {
        if let sender, sender.fingerprint == credentials.fingerprint { return sender.sender }
        let fresh = APNsSender(credentials: credentials, transport: transport)
        sender = (credentials.fingerprint, fresh)
        return fresh
    }
}
