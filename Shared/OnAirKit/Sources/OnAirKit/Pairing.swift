import CryptoKit
import Foundation

/// What the Mac's pairing QR code carries. Everything a device needs to reach and trust the Mac.
public struct PairingInfo: Codable, Sendable, Equatable {
    /// Host names to try in order, e.g. ["Alans-MacBook-Pro.local"].
    public let hosts: [String]
    public let port: UInt16
    /// The Mac's P-256 public key (x9.63). Pinned for TLS *and* used to verify the Mac's frames.
    public let macPublicKey: Data
    /// Single-use secret proving the device saw the Mac's screen.
    public let token: String
    public let expiresAt: Date

    public init(hosts: [String], port: UInt16, macPublicKey: Data, token: String, expiresAt: Date) {
        self.hosts = hosts
        self.port = port
        self.macPublicKey = macPublicKey
        self.token = token
        self.expiresAt = expiresAt
    }

    public static let scheme = "onair"

    /// `onair://pair?d=<base64url JSON>`
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "d", value: (try? Coding.encoder.encode(self))?.base64URL)]
        return components.url!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "pair",
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value,
              let data = Data(base64URL: d),
              let info = try? Coding.decoder.decode(PairingInfo.self, from: data)
        else { return nil }
        self = info
    }

    /// `text` (scanned or pasted) as a pairing link, ignoring surrounding whitespace and
    /// newlines; nil if it isn't one. Doesn't check expiry: see `isExpired(at:)`.
    public init?(link text: String) {
        guard let url = Self.url(fromLink: text) else { return nil }
        self.init(url: url)
    }

    /// `text` trimmed of surrounding whitespace and newlines, as a URL (not yet checked to be a
    /// pairing link).
    public static func url(fromLink text: String) -> URL? {
        URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether the code has run out at `now`; the Mac no longer accepts it.
    public func isExpired(at now: Date = .now) -> Bool { expiresAt <= now }

    public func macKey() throws -> P256.Signing.PublicKey {
        try P256.Signing.PublicKey(macPublicKey: macPublicKey)
    }

    /// The Mac's key `fingerprint`; nil if the key doesn't decode.
    public var fingerprint: String? { (try? macKey())?.fingerprint }

    /// Shown when scanned or pasted text isn't a pairing link.
    public static let notACodeMessage = "That isn't a OnAir pairing code. Use the QR code from Pair a device… on your Mac."
}

extension Data {
    /// Unpadded base64url (RFC 4648 §5), as used in URLs and JWTs.
    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        self.init(base64Encoded: s)
    }
}
