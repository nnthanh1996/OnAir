import CryptoKit
import Foundation
import Security

/// This device's signing identity (the watch's or the iPhone's). In the Secure Enclave when the
/// hardware has one (the private key never exists in app memory); a Keychain-held software key
/// otherwise (e.g. Simulator).
public struct DeviceKey: Sendable {
    public let publicKey: P256.Signing.PublicKey
    private let signer: @Sendable (Data) throws -> P256.Signing.ECDSASignature

    public var keyId: String { publicKey.keyId }

    public func seal(_ message: Message) throws -> Frame {
        try Frame.seal(message, keyId: keyId, sign: signer)
    }

    /// A software key that lives only in memory, never in the Keychain (tests).
    static func inMemory(_ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) -> DeviceKey {
        DeviceKey(publicKey: key.publicKey, signer: { try key.signature(for: $0) })
    }

    // MARK: Persistence

    private enum Kind: UInt8 { case secureEnclave = 1, software = 2 }
    private static let service = "onair.device.key"

    public static func loadOrCreate() throws -> DeviceKey {
        if let stored = try readKeychain() {
            return try restore(stored)
        }
        let (key, stored) = try create()
        try writeKeychain(stored)
        return key
    }

    private static func create() throws -> (DeviceKey, Data) {
        if SecureEnclave.isAvailable {
            let key = try SecureEnclave.P256.Signing.PrivateKey()
            // dataRepresentation is an opaque handle only this device's Secure Enclave can use.
            return (DeviceKey(publicKey: key.publicKey, signer: { try key.signature(for: $0) }),
                    Data([Kind.secureEnclave.rawValue]) + key.dataRepresentation)
        }
        let key = P256.Signing.PrivateKey()
        return (DeviceKey(publicKey: key.publicKey, signer: { try key.signature(for: $0) }),
                Data([Kind.software.rawValue]) + key.rawRepresentation)
    }

    private static func restore(_ stored: Data) throws -> DeviceKey {
        let body = stored.dropFirst()
        switch stored.first.flatMap(Kind.init(rawValue:)) {
        case .secureEnclave:
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: body)
            return DeviceKey(publicKey: key.publicKey, signer: { try key.signature(for: $0) })
        case .software:
            let key = try P256.Signing.PrivateKey(rawRepresentation: body)
            return DeviceKey(publicKey: key.publicKey, signer: { try key.signature(for: $0) })
        case nil:
            throw DeviceKeyError.corrupt
        }
    }

    private static func readKeychain() throws -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess: return item as? Data
        case errSecItemNotFound: return nil
        case let status: throw DeviceKeyError.keychain(status)
        }
    }

    private static func writeKeychain(_ data: Data) throws {
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecValueData: data,
            // Usable after the first unlock (so a notification can wake us), never synced or backed up.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw DeviceKeyError.keychain(status) }
    }
}

public enum DeviceKeyError: LocalizedError {
    case corrupt
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .corrupt:
            "This device's key is damaged. Delete OnAir from this device and pair again."
        case .keychain(errSecMissingEntitlement):
            // A build installed with code signing turned off can't use the Keychain.
            "This copy of OnAir can't use the Keychain. Reinstall it from Xcode with signing on."
        case .keychain(let status):
            "This device couldn't use its Keychain (error \(status))."
        }
    }
}
