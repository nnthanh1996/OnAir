import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// Records APNs requests and answers with a scripted status.
final class FakeAPNs: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var status = 200
    var reason = ""

    var requests: [URLRequest] { lock.withLock { _requests } }

    var transport: APNsSender.Transport {
        { [self] request in
            lock.withLock { _requests.append(request) }
            let body = reason.isEmpty ? Data() : Data(#"{"reason":"\#(reason)"}"#.utf8)
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!)
        }
    }
}

/// A transport-free channel: lets a test authenticate a device session directly on the router.
@MainActor
final class FakeChannel: FrameChannel {
    let kind = LinkKind.wifi
    var sent: [Data] = []
    var closed = false
    func send(_ data: Data, then: (@Sendable () -> Void)?) { sent.append(data); then?() }
    func close() { closed = true }
}

func makeCredentials(sandbox: Bool = true) -> APNsCredentials {
    APNsCredentials(teamId: "TEAM123456", keyId: "KEY1234567", privateKey: P256.Signing.PrivateKey(),
                    topic: PushSettings.topic, sandbox: sandbox)
}

struct APNsSenderTests {
    let token = Data((0..<32).map { UInt8($0) })

    @Test func providerTokenIsAValidES256JWT() async throws {
        let credentials = makeCredentials()
        let jwt = try await APNsSender(credentials: credentials).providerJWT(now: Date(timeIntervalSince1970: 1_800_000_000))
        let parts = jwt.split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        let header = try JSONSerialization.jsonObject(with: #require(Data(base64URL: parts[0]))) as? [String: String]
        let claims = try JSONSerialization.jsonObject(with: #require(Data(base64URL: parts[1]))) as? [String: Any]
        #expect(header == ["alg": "ES256", "kid": "KEY1234567"])
        #expect(claims?["iss"] as? String == "TEAM123456")
        #expect(claims?["iat"] as? Int == 1_800_000_000)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: #require(Data(base64URL: parts[2])))
        #expect(credentials.privateKey.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test func providerTokenIsReusedFor50Minutes() async throws {
        let sender = APNsSender(credentials: makeCredentials())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try await sender.providerJWT(now: t0)
        #expect(try await sender.providerJWT(now: t0 + 49 * 60) == first)
        #expect(try await sender.providerJWT(now: t0 + 51 * 60) != first)
    }

    @Test func requestTargetsTheDeviceAndCarriesNoPromptContent() async throws {
        let apns = FakeAPNs()
        let sender = APNsSender(credentials: makeCredentials(sandbox: true), transport: apns.transport)
        let promptId = UUID()
        let expiresAt = Date(timeIntervalSince1970: 1_800_000_120)
        #expect(try await sender.notifyDecisionWaiting(deviceToken: token, promptId: promptId, expiresAt: expiresAt) == .sent)

        let request = try #require(apns.requests.first)
        #expect(request.url?.absoluteString == "https://api.sandbox.push.apple.com/3/device/" +
                token.map { String(format: "%02x", $0) }.joined())
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "authorization")?.hasPrefix("bearer ") == true)
        #expect(request.value(forHTTPHeaderField: "apns-topic") == "com.alannguyen.onair.watch")
        #expect(request.value(forHTTPHeaderField: "apns-push-type") == "alert")
        #expect(request.value(forHTTPHeaderField: "apns-expiration") == "1800000120")
        let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
        #expect(body?["promptId"] as? String == promptId.uuidString)
        let alert = (body?["aps"] as? [String: Any])?["alert"] as? [String: String]
        #expect(alert == ["title": "OnAir", "body": "A decision is waiting"])
    }

    @Test func productionUsesTheProductionHost() async throws {
        let apns = FakeAPNs()
        let sender = APNsSender(credentials: makeCredentials(sandbox: false), transport: apns.transport)
        _ = try await sender.notifyDecisionWaiting(deviceToken: token, promptId: UUID(), expiresAt: .now + 60)
        #expect(apns.requests.first?.url?.host == "api.push.apple.com")
    }

    @Test(arguments: [(410, ""), (400, "BadDeviceToken"), (400, "DeviceTokenNotForTopic")])
    func deadTokensAreReportedUnregistered(status: Int, reason: String) async throws {
        let apns = FakeAPNs()
        apns.status = status
        apns.reason = reason
        let sender = APNsSender(credentials: makeCredentials(), transport: apns.transport)
        #expect(try await sender.notifyDecisionWaiting(deviceToken: token, promptId: UUID(), expiresAt: .now + 60) == .unregistered)
    }

    @Test func otherFailuresAreRejectedWithTheReason() async throws {
        let apns = FakeAPNs()
        apns.status = 403
        apns.reason = "InvalidProviderToken"
        let sender = APNsSender(credentials: makeCredentials(), transport: apns.transport)
        #expect(try await sender.notifyDecisionWaiting(deviceToken: token, promptId: UUID(), expiresAt: .now + 60)
            == .rejected(status: 403, reason: "InvalidProviderToken"))
    }
}

@MainActor
struct PushNotifierTests {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let hub = PromptHub()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString)/devices.json"))
    let router: SessionRouter
    let apns = FakeAPNs()

    init() {
        router = SessionRouter(identity: identity, hub: hub, registry: registry,
                               pairing: Pairing(identity: identity, port: 0))
    }

    /// Pairs a device (with a push token) directly in the registry.
    func pairedDevice(token: UInt8) throws -> P256.Signing.PrivateKey {
        let key = P256.Signing.PrivateKey()
        try registry.add(publicKey: key.publicKey, name: "Watch \(token)", apnsToken: Data(repeating: token, count: 32))
        return key
    }

    /// Authenticates `key` on a live session, the way a connected watch would.
    func connect(_ key: P256.Signing.PrivateKey) async throws {
        let session = router.open(FakeChannel())
        let frame = try Frame.seal(.sync, keyId: key.publicKey.keyId) { try key.signature(for: $0) }
        await router.receive(try frame.encoded(), from: session)
        #expect(router.isConnected(key.publicKey.keyId))
    }

    func notifier(credentials: APNsCredentials? = makeCredentials()) -> PushNotifier {
        PushNotifier(hub: hub, registry: registry, router: router, credentials: { credentials }, transport: apns.transport)
    }

    @Test func onlyOfflineDevicesAreWoken() async throws {
        let online = try pairedDevice(token: 1)
        _ = try pairedDevice(token: 2)
        try await connect(online)

        #expect(await notifier().notify(makePrompt()) == 1)
        let path = try #require(apns.requests.first?.url?.path)
        #expect(path.hasSuffix(String(repeating: "02", count: 32)))
    }

    /// Pushes use the watch's topic; a phone that somehow has a token in devices.json is skipped.
    @Test func phonesAreNeverPushed() async throws {
        let phone = P256.Signing.PrivateKey()
        try registry.add(publicKey: phone.publicKey, name: "Phone", apnsToken: Data(repeating: 9, count: 32), role: .phone)
        #expect(await notifier().notify(makePrompt()) == 0)
        #expect(apns.requests.isEmpty)
        _ = try pairedDevice(token: 8)
        #expect(await notifier().notify(makePrompt()) == 1)
    }

    @Test func unregisteredTokenIsForgotten() async throws {
        let key = try pairedDevice(token: 3)
        apns.status = 410
        #expect(await notifier().notify(makePrompt()) == 0)
        #expect(registry.devices.first { $0.keyId == key.publicKey.keyId }?.apnsToken == nil)
    }

    @Test func nothingIsSentWithoutCredentials() async throws {
        _ = try pairedDevice(token: 4)
        #expect(await notifier(credentials: nil).notify(makePrompt()) == 0)
        #expect(apns.requests.isEmpty)
    }

    @Test func postingAPromptTriggersAPush() async throws {
        _ = try pairedDevice(token: 5)
        let notifier = notifier()
        notifier.start()
        defer { notifier.stop() }
        _ = Task { await hub.post(makePrompt()) }
        #expect(await eventually { !self.apns.requests.isEmpty })
    }

    /// A reminder (remind later, escalate) wakes an offline watch again.
    @Test func realertTriggersAnotherPush() async throws {
        _ = try pairedDevice(token: 6)
        let notifier = notifier()
        notifier.start()
        defer { notifier.stop() }
        let prompt = makePrompt()
        let waiter = Task { await hub.post(prompt) }
        #expect(await eventually { self.apns.requests.count == 1 })
        hub.realert(prompt.id)
        #expect(await eventually { self.apns.requests.count == 2 })
        hub.cancel(prompt.id)
        _ = await waiter.value
    }

    @Test func connectedTracksAuthenticatedSessionsAndTheirLink() async throws {
        let key = try pairedDevice(token: 8)
        #expect(router.connected.isEmpty)
        let channel = FakeChannel()
        let session = router.open(channel)
        #expect(router.connected.isEmpty) // open but not yet authenticated
        let frame = try Frame.seal(.sync, keyId: key.publicKey.keyId) { try key.signature(for: $0) }
        await router.receive(try frame.encoded(), from: session)
        #expect(router.connected == [key.publicKey.keyId: .wifi])
        router.closed(session)
        #expect(router.connected.isEmpty)
    }

    @Test func deviceCanUpdateItsPushToken() async throws {
        let key = try pairedDevice(token: 6)
        let session = router.open(FakeChannel())
        let newToken = Data(repeating: 7, count: 32)
        let frame = try Frame.seal(.pushToken(newToken), keyId: key.publicKey.keyId) { try key.signature(for: $0) }
        await router.receive(try frame.encoded(), from: session)
        #expect(registry.devices.first?.apnsToken == newToken)
    }
}
