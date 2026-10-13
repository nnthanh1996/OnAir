import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

@MainActor
struct DeviceRegistryTests {
    /// Own folder per test: saving tightens the folder to 0700, which must never hit the shared temp dir.
    let dir = FileManager.default.temporaryDirectory.appending(path: "wc-registry-\(UUID().uuidString)")
    var file: URL { dir.appending(path: "devices.json") }
    let fm = FileManager.default

    func mode(_ url: URL) throws -> Int? { try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
    func listing() throws -> [String] { try fm.contentsOfDirectory(atPath: dir.path).sorted() }

    @Test func roundTripsDevices() throws {
        defer { try? fm.removeItem(at: dir) }
        let watch = P256.Signing.PrivateKey().publicKey
        let phone = P256.Signing.PrivateKey().publicKey
        let a = DeviceRegistry(fileURL: file)
        try a.add(publicKey: watch, name: "Watch", apnsToken: nil)
        try a.add(publicKey: phone, name: "Phone", apnsToken: Data([1, 2]), role: .phone)
        let b = DeviceRegistry(fileURL: file)
        #expect(b.devices == a.devices)
        #expect(b.role(for: phone.keyId) == .phone && b.role(for: watch.keyId) == .watch)
        #expect(b.key(for: watch.keyId)?.x963Representation == watch.x963Representation)
        #expect(b.lastProblem == nil)
    }

    @Test func legacyEntryWithoutRoleIsAWatch() throws {
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = P256.Signing.PrivateKey().publicKey
        let legacy = #"[{"keyId":"\#(key.keyId)","name":"Old","publicKey":"\#(key.x963Representation.base64EncodedString())","pairedAt":700000000}]"#
        try Data(legacy.utf8).write(to: file)
        let r = DeviceRegistry(fileURL: file)
        #expect(r.devices.count == 1 && r.devices[0].role == .watch && r.lastProblem == nil)
    }

    @Test func savesOwnerOnlyAndTightensAnExistingFolder() throws {
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let r = DeviceRegistry(fileURL: file)
        try r.add(publicKey: P256.Signing.PrivateKey().publicKey, name: "Watch", apnsToken: nil)
        #expect(try mode(dir) == 0o700 && mode(file) == 0o600)
        #expect(try listing() == ["devices.json"]) // no temp files left behind
    }

    @Test func corruptFileIsKeptAsideAndNeverOverwritten() throws {
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let damaged = Data(#"[{"keyId":"abc","na"#.utf8) // a half-written file
        try damaged.write(to: file)
        let r = DeviceRegistry(fileURL: file)
        #expect(r.devices.isEmpty && r.lastProblem != nil)
        let backup = dir.appending(path: "devices.json.corrupt")
        #expect(try Data(contentsOf: backup) == damaged)

        try r.add(publicKey: P256.Signing.PrivateKey().publicKey, name: "Watch", apnsToken: nil)
        #expect(try Data(contentsOf: backup) == damaged)
        #expect(DeviceRegistry(fileURL: file).devices.count == 1)

        // A second damaged file gets its own backup instead of replacing the first.
        try Data().write(to: file)
        _ = DeviceRegistry(fileURL: file)
        #expect(try listing() == ["devices.json.2.corrupt", "devices.json.corrupt"])
        #expect(try Data(contentsOf: backup) == damaged)
    }

    @Test func refusesToSaveWhenACorruptFileCannotBeMovedAside() throws {
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let damaged = Data("not json".utf8)
        try damaged.write(to: file)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path) // no renames in here
        let r = DeviceRegistry(fileURL: file)
        #expect(r.devices.isEmpty && r.lastProblem != nil)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #expect(throws: (any Error).self) {
            try r.add(publicKey: P256.Signing.PrivateKey().publicKey, name: "Watch", apnsToken: nil)
        }
        #expect(try Data(contentsOf: file) == damaged)
        #expect(try listing() == ["devices.json"])
    }

    @Test func missingFileIsAnEmptyRegistryWithoutAProblem() {
        let r = DeviceRegistry(fileURL: file)
        #expect(r.devices.isEmpty && r.lastProblem == nil)
        #expect(!fm.fileExists(atPath: dir.path))
    }
}
