import CryptoKit
import Foundation
import Observation
import OnAirKit
import os

public struct Device: Codable, Sendable, Identifiable, Equatable {
    public var id: String { keyId }
    public let keyId: String
    public let name: String
    public let publicKey: Data
    public var apnsToken: Data?
    public let pairedAt: Date
    public var role: DeviceRole

    public init(keyId: String, name: String, publicKey: Data, apnsToken: Data?, pairedAt: Date, role: DeviceRole = .legacyDefault) {
        self.keyId = keyId
        self.name = name
        self.publicKey = publicKey
        self.apnsToken = apnsToken
        self.pairedAt = pairedAt
        self.role = role
    }

    enum CodingKeys: String, CodingKey { case keyId, name, publicKey, apnsToken, pairedAt, role }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyId = try c.decode(String.self, forKey: .keyId)
        name = try c.decode(String.self, forKey: .name)
        publicKey = try c.decode(Data.self, forKey: .publicKey)
        apnsToken = try c.decodeIfPresent(Data.self, forKey: .apnsToken)
        pairedAt = try c.decode(Date.self, forKey: .pairedAt)
        role = try c.decodeIfPresent(DeviceRole.self, forKey: .role) ?? .legacyDefault
    }
}

/// Paired devices, persisted as JSON. Holds only public keys, but is kept owner-only anyway
/// (0700 folder, 0600 file, written temp-then-rename).
///
/// A `devices.json` that can't be read or decoded is never overwritten: it is moved aside as
/// `devices.json.corrupt` (or `.2.corrupt`, ...) and `lastProblem` says so. If it can't even be
/// moved, saving is refused rather than replacing it.
@MainActor @Observable
public final class DeviceRegistry {
    public private(set) var devices: [Device] = []
    /// Why the saved pairings couldn't be used or saved, for the UI. Nil when all is well.
    public private(set) var lastProblem: String?
    @ObservationIgnored private let fileURL: URL
    /// Set when a damaged file couldn't be moved aside: saving would destroy it.
    @ObservationIgnored private var saveBlocked = false
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "devices")
    static let corruptSuffix = ".corrupt"

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/OnAir/devices.json")
    }

    public init(fileURL: URL = DeviceRegistry.defaultURL) {
        self.fileURL = fileURL
        load()
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            devices = try JSONDecoder().decode([Device].self, from: Data(contentsOf: fileURL))
        } catch {
            if PrivateFile.quarantine(fileURL, suffix: Self.corruptSuffix) {
                lastProblem = "Saved pairings were damaged; pair your devices again (a copy was kept)."
                Self.log.error("devices.json was unreadable; moved aside")
            } else {
                saveBlocked = true
                lastProblem = "Saved pairings can't be read; pairing changes won't be saved until the file is fixed."
                Self.log.error("devices.json was unreadable and couldn't be moved aside; saving disabled")
            }
        }
    }

    public func key(for keyId: String) -> P256.Signing.PublicKey? {
        devices.first { $0.keyId == keyId }.flatMap { try? P256.Signing.PublicKey(x963Representation: $0.publicKey) }
    }

    public func add(publicKey: P256.Signing.PublicKey, name: String, apnsToken: Data?, role: DeviceRole = .legacyDefault) throws {
        let device = Device(
            keyId: publicKey.keyId, name: name, publicKey: publicKey.x963Representation,
            apnsToken: apnsToken, pairedAt: .now, role: role
        )
        devices.removeAll { $0.keyId == device.keyId }
        devices.append(device)
        try save()
    }

    public func role(for keyId: String) -> DeviceRole? {
        devices.first { $0.keyId == keyId }?.role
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
        guard !saveBlocked else { throw CocoaError(.fileWriteNoPermission) }
        try PrivateFile.write(JSONEncoder().encode(devices), to: fileURL)
    }
}
