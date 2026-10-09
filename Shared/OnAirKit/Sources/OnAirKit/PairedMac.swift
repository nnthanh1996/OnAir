import CryptoKit
import Foundation

/// The Mac a device is paired with. Public data only; persisted in UserDefaults.
public struct PairedMac: Codable, Equatable, Sendable {
    public let hosts: [String]
    public let port: UInt16
    public let macPublicKey: Data

    public init(hosts: [String], port: UInt16, macPublicKey: Data) {
        self.hosts = hosts
        self.port = port
        self.macPublicKey = macPublicKey
    }

    public func key() throws -> P256.Signing.PublicKey {
        try P256.Signing.PublicKey(macPublicKey: macPublicKey)
    }

    /// The Mac's key `fingerprint`; nil if the stored key doesn't decode.
    public var fingerprint: String? { (try? key())?.fingerprint }

    /// What to call the Mac: its first host name without ".local" (e.g. "Alans-MacBook-Pro"),
    /// or "Mac" when there's none.
    public var displayName: String {
        hosts.first.map { $0.hasSuffix(".local") ? String($0.dropLast(6)) : $0 } ?? "Mac"
    }
}

extension P256.Signing.PublicKey {
    /// A Mac's key as pairing links and `PairedMac` carry it (x9.63).
    init(macPublicKey: Data) throws {
        try self.init(x963Representation: macPublicKey)
    }
}
