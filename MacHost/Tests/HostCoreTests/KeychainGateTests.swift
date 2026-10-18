import Foundation
import Security
import Testing
@testable import HostCore

/// The gate only ever runs the injected `load`; nothing here touches the real Keychain.
@MainActor
struct KeychainGateTests {
    private struct Boom: Error {}

    /// A `load` that counts calls, waits until released, then fails or succeeds as told.
    @MainActor
    final class FakeLoad {
        var calls = 0
        var failures: [Error?] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []
        var holding = false

        func run() async throws {
            calls += 1
            if holding { await withCheckedContinuation { waiters.append($0) } }
            if let failure = failures.isEmpty ? nil : failures.removeFirst() { throw failure }
        }

        func release() {
            holding = false
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    @Test func startsNotNeededAndCachesASuccess() async {
        let load = FakeLoad()
        let gate = KeychainGate(load: load.run)
        #expect(gate.access == .notNeeded)
        #expect(await gate.unlock())
        #expect(gate.access == .allowed)
        #expect(await gate.unlock())
        #expect(load.calls == 1)
    }

    @Test func concurrentCallersShareOneAttemptWhileWaiting() async {
        let load = FakeLoad()
        load.holding = true
        let gate = KeychainGate(load: load.run)
        async let first = gate.unlock()
        async let second = gate.unlock()
        while load.calls == 0 { await Task.yield() }
        #expect(gate.access == .waiting)
        load.release()
        let results = await [first, second]
        #expect(results == [true, true])
        #expect(load.calls == 1)
    }

    @Test func aFailureAllowsARetry() async {
        let load = FakeLoad()
        load.failures = [IdentityError.keychain(errSecUserCanceled), nil]
        let gate = KeychainGate(load: load.run)
        #expect(await !gate.unlock())
        #expect(gate.access == .failed("Keychain access was denied. OnAir needs it to keep this Mac's key."))
        #expect(await gate.unlock())
        #expect(gate.access == .allowed)
        #expect(load.calls == 2)
    }

    @Test func failureMessages() {
        let denied = "Keychain access was denied. OnAir needs it to keep this Mac's key."
        #expect(KeychainGate.message(for: IdentityError.keychain(errSecAuthFailed)) == denied)
        #expect(KeychainGate.message(for: IdentityError.keychain(errSecUserCanceled)) == denied)
        #expect(KeychainGate.message(for: IdentityError.keychain(errSecItemNotFound)).hasPrefix("Couldn't read the Keychain: "))
        #expect(KeychainGate.message(for: Boom()).hasPrefix("Couldn't read the Keychain: "))
    }
}
