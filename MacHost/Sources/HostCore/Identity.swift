import CryptoKit
import Foundation
import Network
import Security
import WatchClawKit
import X509

/// The Mac's long-lived P-256 key. It is the TLS server key *and* the key that signs the
/// Mac's frames, so devices pin exactly one thing: its public key.
public struct Identity: Sendable {
    public let privateKey: P256.Signing.PrivateKey
    public var publicKey: P256.Signing.PublicKey { privateKey.publicKey }

    public init(privateKey: P256.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    public func seal(_ message: Message) throws -> Frame {
        try Frame.seal(message, keyId: publicKey.keyId) { try privateKey.signature(for: $0) }
    }

    /// TLS identity built in memory: a fresh self-signed certificate around the persistent key.
    /// The certificate is disposable because devices pin the key, not the certificate.
    func tlsIdentity() throws -> sec_identity_t {
        let key = Certificate.PrivateKey(privateKey)
        let name = try DistinguishedName { CommonName("watchClaw Host") }
        let now = Date.now
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: key.publicKey,
            notValidBefore: now - 3600,
            notValidAfter: now + 365 * 24 * 3600,
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
            },
            issuerPrivateKey: key
        )
        let der = Data(try certificate.serializeAsPEM().derBytes)

        var error: Unmanaged<CFError>?
        guard let secCertificate = SecCertificateCreateWithData(nil, der as CFData),
              let secKey = SecKeyCreateWithData(
                  privateKey.x963Representation as CFData,
                  [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary,
                  &error),
              let secIdentity = SecIdentityCreate(nil, secCertificate, secKey),
              let identity = sec_identity_create(secIdentity)
        else { throw error?.takeRetainedValue() ?? IdentityError.tlsIdentity }
        return identity
    }

    // MARK: Keychain persistence

    private static let service = "watchClaw.host.identity"

    /// Loads the key from the Keychain, creating and storing one on first launch.
    public static func loadOrCreate() throws -> Identity {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: "p256",
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data else { throw IdentityError.keychain(errSecDecode) }
            return Identity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: data))
        case errSecItemNotFound:
            let identity = Identity(privateKey: P256.Signing.PrivateKey())
            let add: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: "p256",
                kSecAttrLabel: "watchClaw Host identity",
                kSecValueData: identity.privateKey.rawRepresentation,
            ]
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw IdentityError.keychain(status) }
            return identity
        case let status:
            throw IdentityError.keychain(status)
        }
    }
}

public enum IdentityError: Error {
    case tlsIdentity
    case keychain(OSStatus)
}
