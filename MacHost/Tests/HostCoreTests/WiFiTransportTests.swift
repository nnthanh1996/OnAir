import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// Plays the watch: its own signing key, the real pinned `WiFiLink`, and verification of the Mac's frames.
final class TestDevice: Sendable {
    let key: P256.Signing.PrivateKey
    let macKey: P256.Signing.PublicKey
    let link: WiFiLink

    init(pinning macKey: P256.Signing.PublicKey, key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
        self.key = key
        self.macKey = macKey
        link = WiFiLink(pinnedKey: macKey)
    }

    func frame(_ message: Message) throws -> Frame {
        try Frame.seal(message, keyId: key.publicKey.keyId) { try key.signature(for: $0) }
    }

    func send(_ message: Message) async throws {
        try await link.send(frame(message))
    }

    /// Next message from the Mac, rejecting anything not signed by the pinned Mac key.
    func next() async throws -> Message {
        try await link.receive().open { [macKey] in $0 == macKey.keyId ? macKey : nil }.message
    }

    func register(token: String) async throws {
        try await send(.register(publicKey: key.publicKey.x963Representation, deviceName: "Test Watch",
                                 pairingToken: token, apnsToken: nil, role: nil))
    }
}

@MainActor
final class WiFiTransportTests {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let hub = PromptHub()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString)/devices.json"))
    let pairing: Pairing
    let router: SessionRouter
    let transport: WiFiTransport
    var port: UInt16 = 0

    init() async throws {
        pairing = Pairing(identity: identity, port: 0)
        router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: pairing)
        transport = WiFiTransport(router: router, identity: identity, port: 0)
        router.start()
        port = try await transport.start()
    }

    isolated deinit {
        transport.stop()
        router.stop()
    }

    func connectedDevice(key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) async throws -> TestDevice {
        let device = TestDevice(pinning: identity.publicKey, key: key)
        try await device.link.connect(host: "127.0.0.1", port: port)
        return device
    }

    func pairedDevice() async throws -> TestDevice {
        let device = try await connectedDevice()
        try await device.register(token: pairing.begin().token)
        #expect(await eventually { self.pairing.awaitingApproval == "Test Watch" })
        pairing.decide(true)
        #expect(try await device.next() == .registered)
        return device
    }

    /// Another app holding the port (e.g. Brilliant on 47823) mustn't stop OnAir listening.
    @Test func fallsBackWhenPortIsTaken() async throws {
        let second = WiFiTransport(router: router, identity: identity, port: port, fallbacks: [0])
        let bound = try await second.start()
        defer { second.stop() }
        #expect(bound != port && bound != 0)
        #expect(second.port == bound)
        let device = TestDevice(pinning: identity.publicKey)
        try await device.link.connect(host: "127.0.0.1", port: bound)
    }

    @Test func throwsWhenEveryPortIsTaken() async throws {
        let second = WiFiTransport(router: router, identity: identity, port: port)
        await #expect(throws: (any Error).self) { try await second.start() }
    }

    @Test func pairingThenPushedPromptThenChoose() async throws {
        let device = try await pairedDevice()
        #expect(registry.devices.map(\.name) == ["Test Watch"])

        let prompt = makePrompt()
        let outcome = Task { await hub.post(prompt) }
        #expect(try await device.next() == .prompt(prompt)) // pushed by the Mac, unrequested

        try await device.send(.choose(promptId: prompt.id, optionId: "1"))
        // Direct reply first, then the broadcast every connected device gets.
        #expect(try await device.next() == .result(ok: true, message: "Deploy"))
        #expect(try await device.next() == .promptClosed(id: prompt.id, reason: .answered))
        #expect(await outcome.value == .answered(Option(id: "1", label: "Deploy")))
    }

    @Test func reconnectingDeviceSyncsPendingPrompts() async throws {
        let first = try await pairedDevice()
        first.link.close()
        let prompt = makePrompt()
        _ = Task { await hub.post(prompt) }
        #expect(await eventually { !self.hub.pending.isEmpty })

        // Same key, new connection: any signed frame from a paired key authenticates it.
        let reconnected = try await connectedDevice(key: first.key)
        try await reconnected.send(.sync)
        #expect(try await reconnected.next() == .prompt(prompt))
    }

    @Test func wrongPinFailsTheHandshake() async throws {
        let impostorPin = P256.Signing.PrivateKey().publicKey
        let device = TestDevice(pinning: impostorPin)
        await #expect(throws: (any Error).self) {
            try await device.link.connect(host: "127.0.0.1", port: self.port)
        }
    }

    @Test func wrongTokenIsRejectedAndClosesTheWindow() async throws {
        let offer = pairing.begin()
        let device = try await connectedDevice()
        try await device.register(token: "not-the-token")
        #expect(try await device.next() == .error(code: "pairing", message: "Pairing code invalid or expired"))
        #expect(registry.devices.isEmpty)

        // The real token no longer works either: any presentation consumes the window.
        let second = try await connectedDevice()
        try await second.register(token: offer.token)
        #expect(try await second.next() == .error(code: "pairing", message: "Pairing code invalid or expired"))
    }

    @Test func deniedApprovalIsRejected() async throws {
        let device = try await connectedDevice()
        try await device.register(token: pairing.begin().token)
        #expect(await eventually { self.pairing.awaitingApproval != nil })
        pairing.decide(false)
        #expect(try await device.next() == .error(code: "denied", message: "Pairing was not approved on the Mac"))
        #expect(registry.devices.isEmpty)
    }

    @Test func unpairedDeviceIsRejected() async throws {
        let device = try await connectedDevice()
        try await device.send(.sync)
        #expect(try await device.next() == .error(code: "unauthenticated", message: "Connection refused"))
    }

    @Test func replayedFrameIsRejected() async throws {
        let device = try await pairedDevice()
        let frame = try device.frame(.choose(promptId: UUID(), optionId: "1"))
        try await device.link.send(frame)
        #expect(try await device.next() == .error(code: "unknownPrompt", message: "Answer not accepted"))
        try await device.link.send(frame)
        #expect(try await device.next() == .error(code: "replay", message: "Stale or repeated frame"))
    }

    @Test func unpairingRemovesTheDeviceAndEndsItsSession() async throws {
        let device = try await pairedDevice()
        try await device.send(.unpair)
        #expect(await eventually { self.registry.devices.isEmpty })
        await #expect(throws: (any Error).self) { _ = try await device.next() }
    }

    @Test func revokedDeviceIsDisconnected() async throws {
        let device = try await pairedDevice()
        try router.revoke(device.key.publicKey.keyId)
        #expect(registry.devices.isEmpty)
        await #expect(throws: (any Error).self) { _ = try await device.next() }
    }
}
