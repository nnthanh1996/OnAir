import CryptoKit
import Foundation
import Observation
import WatchClawKit

public struct Device: Codable, Sendable, Identifiable, Equatable {
    public var id: String { keyId }
    public let keyId: String
    public let name: String
    public let publicKey: Data
    public var apnsToken: Data?
    public let pairedAt: Date
}

/// Paired devices, persisted as JSON. Holds only public keys, but is kept owner-only anyway.
@MainActor @Observable
public final class DeviceRegistry {
    public private(set) var devices: [Device] = []
    @ObservationIgnored private let fileURL: URL

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/watchClaw/devices.json")
    }

    public init(fileURL: URL = DeviceRegistry.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Device].self, from: data) {
            devices = saved
        }
    }

    public func key(for keyId: String) -> P256.Signing.PublicKey? {
        devices.first { $0.keyId == keyId }.flatMap { try? P256.Signing.PublicKey(x963Representation: $0.publicKey) }
    }

    public func add(publicKey: P256.Signing.PublicKey, name: String, apnsToken: Data?) throws {
        let device = Device(
            keyId: publicKey.keyId, name: name, publicKey: publicKey.x963Representation,
            apnsToken: apnsToken, pairedAt: .now
        )
        devices.removeAll { $0.keyId == device.keyId }
        devices.append(device)
        try save()
    }

    /// Records (or clears, with nil) the device's push token. Unknown devices are ignored.
    public func setPushToken(_ token: Data?, for keyId: String) throws {
        guard let index = devices.firstIndex(where: { $0.keyId == keyId }), devices[index].apnsToken != token else { return }
        devices[index].apnsToken = token
        try save()
    }

    public func remove(_ keyId: String) throws {
        devices.removeAll { $0.keyId == keyId }
        try save()
    }

    private func save() throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(devices).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
    }
}
