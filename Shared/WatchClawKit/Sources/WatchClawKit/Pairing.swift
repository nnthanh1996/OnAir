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

    public static let scheme = "watchclaw"

    /// `watchclaw://pair?d=<base64url JSON>`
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

    public func macKey() throws -> P256.Signing.PublicKey {
        try P256.Signing.PublicKey(x963Representation: macPublicKey)
    }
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
