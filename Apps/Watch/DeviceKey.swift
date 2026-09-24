import CryptoKit
import Foundation
import Security
import WatchClawKit

/// The watch's signing identity. In the Secure Enclave when the hardware has one (the private
/// key never exists in app memory); a Keychain-held software key otherwise (e.g. Simulator).
struct DeviceKey: Sendable {
    let publicKey: P256.Signing.PublicKey
    private let signer: @Sendable (Data) throws -> P256.Signing.ECDSASignature

    var keyId: String { publicKey.keyId }

    func seal(_ message: Message) throws -> Frame {
        try Frame.seal(message, keyId: keyId, sign: signer)
    }

    // MARK: Persistence

    private enum Kind: UInt8 { case secureEnclave = 1, software = 2 }
    private static let service = "watchClaw.device.key"

    static func loadOrCreate() throws -> DeviceKey {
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

enum DeviceKeyError: Error {
    case corrupt
    case keychain(OSStatus)
}
