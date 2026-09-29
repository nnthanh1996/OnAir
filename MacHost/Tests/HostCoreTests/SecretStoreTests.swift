import CryptoKit
import Foundation
import Testing
@testable import HostCore

struct SecretStoreTests {
    @Test func identityIsCreatedOnceThenReused() async throws {
        let store = SecretStore(storage: .memory())
        let first = try await Identity.load(from: store)
        let second = try await Identity.load(from: store)
        #expect(first.publicKey.rawRepresentation == second.publicKey.rawRepresentation)
    }

    @Test func secretsSurviveANewStoreOnTheSameStorage() async throws {
        let storage = SecretStore.Storage.memory()
        let key = try await Identity.load(from: SecretStore(storage: storage)).publicKey
        try await SecretStore(storage: storage).update { $0.openClawToken = "t" }
        let reopened = try await SecretStore(storage: storage).load()
        #expect(reopened.openClawToken == "t")
        #expect(try await Identity.load(from: SecretStore(storage: storage)).publicKey.rawRepresentation == key.rawRepresentation)
    }

    /// The old one-item-per-secret layout is taken over, so paired watches keep the same Mac key.
    @Test func legacyItemsAreMigratedOnceAndDropped() async throws {
        let macKey = P256.Signing.PrivateKey()
        let legacy = Secrets(macKey: macKey.rawRepresentation, openClawToken: "gateway")
        let storage = SecretStore.Storage.memory(legacy: legacy)
        let identity = try await Identity.load(from: SecretStore(storage: storage))
        #expect(identity.publicKey.rawRepresentation == macKey.publicKey.rawRepresentation)
        #expect(storage.legacy() == nil)
        #expect(try await SecretStore(storage: storage).load().openClawToken == "gateway")
    }

    @Test func unchangedUpdateDoesNotWrite() async throws {
        let writes = Counter()
        let base = SecretStore.Storage.memory(Secrets(openClawToken: "t"))
        let storage = SecretStore.Storage(read: base.read, write: { writes.add(); try base.write($0) })
        let store = SecretStore(storage: storage)
        try await store.update { $0.openClawToken = "t" }
        #expect(writes.count == 0)
        try await store.update { $0.openClawToken = "u" }
        #expect(writes.count == 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}
