import CryptoKit
import Foundation

/// The signed payload inside a Frame.
public struct Envelope: Codable, Sendable, Equatable {
    public let message: Message
    public let ts: Date
    public let nonce: Data
}

/// Signed wire unit, identical on Wi‑Fi and BLE.
///
/// The signature covers the exact `payload` bytes, so there is no JSON
/// canonicalization to get wrong: the receiver verifies the bytes it received,
/// and only then decodes them.
public struct Frame: Codable, Sendable {
    /// Unsigned hint telling the receiver which pinned key to verify with.
    public let keyId: String
    public let payload: Data
    public let signature: Data

    /// Domain separation, so a OnAir signature can never be replayed as some other protocol's.
    static let domain = Data("onair.frame.v1".utf8)

    public enum Failure: Error, Equatable {
        case unknownKey
        case badSignature
        case malformed
    }

    /// `sign` is a closure so both software keys (Mac) and Secure Enclave keys (watch) work.
    public static func seal(
        _ message: Message,
        keyId: String,
        now: Date = .now,
        sign: (Data) throws -> P256.Signing.ECDSASignature
    ) throws -> Frame {
        let envelope = Envelope(message: message, ts: now, nonce: randomNonce())
        let payload = try Coding.encoder.encode(envelope)
        let signature = try sign(domain + payload)
        return Frame(keyId: keyId, payload: payload, signature: signature.rawRepresentation)
    }

    /// Verifies the signature against the pinned key for `keyId`, then decodes.
    /// Replay/freshness checks are the caller's job (see `ReplayGuard`).
    public func open(keyLookup: (String) -> P256.Signing.PublicKey?) throws -> Envelope {
        guard let key = keyLookup(keyId) else { throw Failure.unknownKey }
        guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
              key.isValidSignature(sig, for: Frame.domain + payload)
        else { throw Failure.badSignature }
        guard let envelope = try? Coding.decoder.decode(Envelope.self, from: payload) else {
            throw Failure.malformed
        }
        return envelope
    }

    /// Opens a `register` frame, whose signer isn't known yet: it must be signed by the very
    /// key it registers (proof of possession). Returns that key alongside the envelope.
    public func openRegistration() throws -> (Envelope, P256.Signing.PublicKey) {
        guard let unverified = try? Coding.decoder.decode(Envelope.self, from: payload),
              case .register(let publicKey, _, _, _, _) = unverified.message,
              let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              key.keyId == keyId
        else { throw Failure.malformed }
        return (try open { $0 == key.keyId ? key : nil }, key)
    }

    public func encoded() throws -> Data { try Coding.encoder.encode(self) }
    public static func decode(_ data: Data) throws -> Frame { try Coding.decoder.decode(Frame.self, from: data) }

    private static func randomNonce() -> Data {
        Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) })
    }
}

extension P256.Signing.PublicKey {
    /// Stable short identifier for a public key: first 16 bytes of SHA-256, hex.
    public var keyId: String {
        SHA256.hash(data: x963Representation).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The short form of `keyId` people see and devices compare: its first 8 hex characters.
    /// Names a Mac in unpair requests between iPhone and watch, and in its Bluetooth name.
    public var fingerprint: String { Self.fingerprint(ofKeyId: keyId) }

    /// `fingerprint` for a key known only by its `keyId`.
    public static func fingerprint(ofKeyId keyId: String) -> String { String(keyId.prefix(8)) }
}

enum Coding {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
}
