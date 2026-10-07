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
        try P256.Signing.PublicKey(x963Representation: macPublicKey)
    }
}
