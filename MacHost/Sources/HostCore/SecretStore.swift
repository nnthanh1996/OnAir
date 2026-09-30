import Foundation
import Security

/// Everything secret this Mac keeps, stored together so macOS asks for Keychain access at
/// most once per launch (it asks per item, and again whenever the app's signature changes).
public struct Secrets: Codable, Sendable, Equatable {
    /// The Mac's P-256 identity key (raw), which paired watches pin.
    public var macKey: Data?
    /// The Ed25519 key this Mac uses as an OpenClaw device (raw).
    public var openClawKey: Data?
    /// The OpenClaw gateway token.
    public var openClawToken: String?
    /// The APNs `.p8` key, PEM.
    public var apnsKey: String?

    public init(macKey: Data? = nil, openClawKey: Data? = nil, openClawToken: String? = nil, apnsKey: String? = nil) {
        self.macKey = macKey
        self.openClawKey = openClawKey
        self.openClawToken = openClawToken
        self.apnsKey = apnsKey
    }
}

/// Reads the secrets once and keeps them in memory; changes are written back as one item.
///
/// Keychain calls can wait on macOS's "allow access" dialog, so they run in this actor, off
/// the main thread, and the app stays usable meanwhile.
public actor SecretStore {
    /// Where the secrets live. `keychain` in the app; tests use `memory`.
    public struct Storage: Sendable {
        let read: @Sendable () throws -> Data?
        let write: @Sendable (Data) throws -> Void
        /// Secrets from before they were stored together, taken over on first load.
        let legacy: @Sendable () -> Secrets?
        /// Removes the old copies once they're saved together.
        let dropLegacy: @Sendable () -> Void

        public init(read: @escaping @Sendable () throws -> Data?, write: @escaping @Sendable (Data) throws -> Void,
                    legacy: @escaping @Sendable () -> Secrets? = { nil }, dropLegacy: @escaping @Sendable () -> Void = {}) {
            self.read = read
            self.write = write
            self.legacy = legacy
            self.dropLegacy = dropLegacy
        }
    }

    private let storage: Storage
    private var cached: Secrets?

    public init(storage: Storage = .keychain) {
        self.storage = storage
    }

    /// The secrets, reading (or migrating) them on first use.
    public func load() throws -> Secrets {
        if let cached { return cached }
        let secrets: Secrets
        if let data = try storage.read() {
            secrets = try JSONDecoder().decode(Secrets.self, from: data)
        } else if let legacy = storage.legacy() {
            secrets = legacy
            try storage.write(try JSONEncoder().encode(secrets))
            storage.dropLegacy()
        } else {
            secrets = Secrets()
        }
        cached = secrets
        return secrets
    }

    /// Applies `change` and saves if anything changed; returns the result.
    @discardableResult
    public func update(_ change: @Sendable (inout Secrets) throws -> Void) throws -> Secrets {
        var secrets = try load()
        try change(&secrets)
        guard secrets != cached else { return secrets }
        try storage.write(try JSONEncoder().encode(secrets))
        cached = secrets
        return secrets
    }
}

extension SecretStore.Storage {
    public static let keychain = SecretStore.Storage(
        read: { try Keychain.read(service: Keychain.service) },
        write: { try Keychain.write($0, service: Keychain.service, label: "OnAir Host") },
        legacy: { Keychain.legacySecrets() },
        dropLegacy: { Keychain.deleteLegacyItems() }
    )

    /// In memory, for tests: `legacy` plays the old separate items.
    public static func memory(_ initial: Secrets? = nil, legacy: Secrets? = nil) -> SecretStore.Storage {
        let box = Box(initial.flatMap { try? JSONEncoder().encode($0) })
        let old = Box(legacy)
        return SecretStore.Storage(read: { box.value }, write: { box.value = $0 },
                                   legacy: { old.value }, dropLegacy: { old.value = nil })
    }

    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}

/// Generic-password items in the login keychain.
enum Keychain {
    static let service = "onair.host"

    static func read(service: String) throws -> Data? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnData: true]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess: return item as? Data
        case errSecItemNotFound: return nil
        case let status: throw IdentityError.keychain(status)
        }
    }

    static func write(_ data: Data, service: String, label: String) throws {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData] = data
            add[kSecAttrLabel] = label
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw IdentityError.keychain(status) }
    }

    // MARK: Before the rename to OnAir, and before secrets were stored together

    /// The single item the secrets lived in under the app's earlier name (WatchClaw).
    private static let previousService = "watchClaw.host"

    /// Older still: one item per secret.
    private static let legacyServices = (
        mac: "watchClaw.host.identity", openClawKey: "watchClaw.openclaw.device",
        openClawToken: "watchClaw.openclaw.token", apns: "watchClaw.apns.key"
    )

    /// The old items' contents, or nil when there are none. Reading them may ask for access
    /// once more each; after the move they are deleted.
    static func legacySecrets() -> Secrets? {
        if let data = try? read(service: previousService),
           let secrets = try? JSONDecoder().decode(Secrets.self, from: data) {
            return secrets
        }
        let names = legacyServices
        let secrets = Secrets(
            macKey: try? read(service: names.mac),
            openClawKey: try? read(service: names.openClawKey),
            openClawToken: (try? read(service: names.openClawToken)).flatMap { String(data: $0, encoding: .utf8) },
            apnsKey: (try? read(service: names.apns)).flatMap { String(data: $0, encoding: .utf8) }
        )
        return secrets == Secrets() ? nil : secrets
    }

    static func deleteLegacyItems() {
        let names = legacyServices
        for service in [previousService, names.mac, names.openClawKey, names.openClawToken, names.apns] {
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        }
    }
}
