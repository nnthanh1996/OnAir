import CryptoKit
import Foundation
import Testing
@testable import OnAirKit

@MainActor
struct MacSessionTests {
    @Test func startsUnpairedWithoutAStoredMac() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let s = MacSession(role: .phone, deviceName: { "iPhone" }, defaults: d)
        #expect(s.status == .unpaired)
        #expect(s.mac == nil)
    }

    @Test func existingWatchPairingIsReadFromTheOldKey() throws {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let mac = PairedMac(hosts: ["m.local"], port: 1, macPublicKey: Data([4]))
        d.set(try JSONEncoder().encode(mac), forKey: "pairedMac") // the key WatchModel has always used
        let s = MacSession(role: .watch, deviceName: { "Watch" }, defaults: d)
        #expect(s.mac == mac)
        #expect(s.status == .offline("Not connected"))
    }

    @Test func voiceTurnOverAnUnpairedSessionSaysSo() async {
        let s = MacSession(role: .watch, deviceName: { "Watch" }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let voice = VoiceTurn(session: s)
        #expect(await voice.start("what's waiting") == .speak(VoiceLines.notPaired))
        #expect(!voice.isActive)
    }

    @Test func invalidPairingLinkIsReportedNotThrown() async {
        let s = MacSession(role: .phone, deviceName: { "iPhone" }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await s.pair(with: URL(string: "https://example.com")!, apnsToken: nil)
        #expect(s.notice == "Invalid pairing link")
        #expect(s.status == .unpaired)
    }

    // MARK: Driven by fake links (no network, no Keychain)

    private func session(_ defaults: UserDefaults, _ fake: FakeConnector, key: DeviceKey = .inMemory(),
                         role: DeviceRole = .phone) -> MacSession {
        MacSession(role: role, deviceName: { "Test" }, defaults: defaults,
                   connector: fake.connector, deviceKey: { key })
    }

    private func defaults(pairedWith mac: PairedMac? = nil) throws -> UserDefaults {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        if let mac { d.set(try JSONEncoder().encode(mac), forKey: "pairedMac") }
        return d
    }

    /// What's under `key`, read the way every version so far has (JSON `PairedMac`).
    private func stored(_ d: UserDefaults, _ key: String) -> PairedMac? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
    }

    private func messages(_ link: FakeLink, signedBy key: DeviceKey) throws -> [Message] {
        try link.sent.map { try $0.open { $0 == key.keyId ? key.publicKey : nil }.message }
    }

    @Test func pendingUnpairIsReadFromItsKey() async throws {
        let mac = FakeMac()
        let d = try defaults()
        d.set(try JSONEncoder().encode(mac.pairedMac), forKey: "pendingUnpair") // the key used so far
        let fake = FakeConnector()
        let s = session(d, fake)
        s.connect() // no Mac paired, but a good moment to deliver the unpair
        #expect(await eventually { fake.reachCount == 1 })
    }

    @Test func firstMacMessageMarksTheSessionConnected() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let link = FakeLink(kind: .wifi)
        fake.links = [link]
        let key = DeviceKey.inMemory()
        let s = session(try defaults(pairedWith: mac.pairedMac), fake, key: key)
        var received: [Message] = []
        var started = 0
        s.onSessionStart = { started += 1 }
        s.onMessage = { received.append($0) }
        s.connect()
        #expect(await eventually { link.sent.count == 1 })
        #expect(try messages(link, signedBy: key) == [.sync])
        #expect(s.status == .connecting) // TLS up is not enough: the Mac must answer
        #expect(started == 1)

        link.push(try mac.frame(.activity(working: false, app: nil)))
        #expect(await eventually { s.status == .connected(.wifi) })
        #expect(s.isConnected)
        #expect(received == [.activity(working: false, app: nil)])
        s.disconnect()
        #expect(s.status == .offline("Not connected"))
        #expect(link.isClosed)
    }

    @Test func aLinkThatDropsBeforeTheMacAnswersIsUnreachable() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let link = FakeLink()
        fake.links = [link]
        let s = session(try defaults(pairedWith: mac.pairedMac), fake)
        s.connect()
        #expect(await eventually { link.sent.count == 1 })
        link.close()
        #expect(await eventually { s.status == .offline("Mac not reachable") })
        s.disconnect()
    }

    @Test func aDropAfterTheMacAnsweredIsALostConnection() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let link = FakeLink(kind: .bluetooth)
        fake.links = [link]
        let s = session(try defaults(pairedWith: mac.pairedMac), fake)
        s.connect()
        link.push(try mac.frame(.activity(working: true, app: nil)))
        #expect(await eventually { s.status == .connected(.bluetooth) })
        link.close()
        #expect(await eventually { s.status == .offline("Connection lost") })
        s.disconnect()
    }

    @Test func unauthenticatedForgetsTheMac() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let link = FakeLink()
        fake.links = [link]
        let d = try defaults(pairedWith: mac.pairedMac)
        let s = session(d, fake)
        var forgotten = 0
        s.onForgotten = { forgotten += 1 }
        s.connect()
        link.push(try mac.frame(.error(code: "unauthenticated", message: "Unknown device")))
        #expect(await eventually { s.status == .unpaired })
        #expect(s.mac == nil)
        #expect(d.data(forKey: "pairedMac") == nil)
        #expect(forgotten == 1)
        #expect(s.notice == "Your Mac no longer recognizes this device. Pair it again.")
        #expect(await eventually { link.isClosed })
        // The loop ended with the pairing: no further attempts.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(fake.reachCount == 1)
    }

    @Test func unpairWhileOfflineIsKeptUntilTheMacHearsIt() async throws {
        let mac = FakeMac()
        let fake = FakeConnector() // no links: the Mac can't be reached
        let d = try defaults(pairedWith: mac.pairedMac)
        let key = DeviceKey.inMemory()
        let s = session(d, fake, key: key)
        var forgotten = 0
        s.onForgotten = { forgotten += 1 }

        await s.unpair(fingerprint: try #require(mac.pairedMac.fingerprint))
        #expect(s.mac == nil && s.status == .unpaired && forgotten == 1)
        #expect(d.data(forKey: "pairedMac") == nil)
        #expect(stored(d, "pendingUnpair") == mac.pairedMac)
        #expect(await eventually { fake.reachCount == 1 }) // tried at once, failed

        // Reachable again: the Mac takes the unpair and closes the link.
        let link = FakeLink()
        link.afterSend = { $0.close() }
        fake.links = [link]
        #expect(await eventually {
            s.connect() // what the app does when it becomes active
            return d.data(forKey: "pendingUnpair") == nil
        })
        #expect(try messages(link, signedBy: key) == [.unpair])
        #expect(link.isClosed)
    }

    @Test func unpairForAnotherMacIsIgnored() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let d = try defaults(pairedWith: mac.pairedMac)
        let s = session(d, fake)
        await s.unpair(fingerprint: "00000000")
        #expect(s.mac == mac.pairedMac)
        #expect(d.data(forKey: "pendingUnpair") == nil)
        #expect(fake.reachCount == 0)
    }

    @Test func pairingTheSameMacAgainDropsItsPendingUnpair() async throws {
        let mac = FakeMac()
        let d = try defaults()
        d.set(try JSONEncoder().encode(mac.pairedMac), forKey: "pendingUnpair")
        let fake = FakeConnector()
        let pairing = FakeLink()
        pairing.push(try mac.frame(.registered))
        let next = FakeLink() // the session the pairing starts
        fake.links = [pairing, next]
        let key = DeviceKey.inMemory()
        let s = session(d, fake, key: key, role: .watch)

        await s.pair(with: mac.pairingURL(token: "secret"), apnsToken: nil)
        #expect(s.mac == mac.pairedMac)
        #expect(stored(d, "pairedMac") == mac.pairedMac)
        #expect(d.data(forKey: "pendingUnpair") == nil)
        #expect(s.notice == "Paired")
        #expect(pairing.isClosed)
        let (envelope, signer) = try #require(pairing.sent.first).openRegistration()
        #expect(signer.keyId == key.keyId)
        #expect(envelope.message == .register(publicKey: key.publicKey.x963Representation, deviceName: "Test",
                                              pairingToken: "secret", apnsToken: nil, role: .watch))
        #expect(await eventually { next.sent.count == 1 }) // connected to the new Mac: `sync`
        s.disconnect()
    }

    @Test func connectIsIgnoredWhilePairing() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        fake.holdNextReach = true
        let s = session(try defaults(), fake)
        let pairing = Task { await s.pair(with: mac.pairingURL(), apnsToken: nil) }
        #expect(await eventually { fake.held != nil })
        #expect(s.status == .pairing)
        s.connect()
        s.reconnect()
        #expect(fake.reachCount == 1)
        fake.resumeHeld(throwing: URLError(.cannotConnectToHost))
        await pairing.value
        #expect(s.status == .unpaired)
        #expect(s.notice?.hasPrefix("Pairing failed: ") == true)
        #expect(fake.reachCount == 1)
    }

    @Test func pairingErrorFromTheMacIsShown() async throws {
        let mac = FakeMac()
        let fake = FakeConnector()
        let link = FakeLink()
        link.push(try mac.frame(.error(code: "badToken", message: "That code was already used")))
        fake.links = [link]
        let s = session(try defaults(), fake)
        await s.pair(with: mac.pairingURL(), apnsToken: nil)
        #expect(s.status == .unpaired)
        #expect(s.notice == "That code was already used")
        #expect(s.mac == nil)
    }

    // MARK: Backoff

    @Test func backoffDoublesUpToTheMaximum() {
        var b = ReconnectBackoff(max: .seconds(5))
        let waits = (0..<5).map { _ in b.next(accepted: false) }
        #expect(waits == [.seconds(1), .seconds(2), .seconds(4), .seconds(5), .seconds(5)])
    }

    @Test func anAcceptedSessionStartsTheBackoffOver() {
        var b = ReconnectBackoff(max: .seconds(300))
        _ = b.next(accepted: false)
        _ = b.next(accepted: false)
        #expect(b.next(accepted: false) == .seconds(4))
        #expect(b.next(accepted: true) == .seconds(1))
        #expect(b.next(accepted: false) == .seconds(2))
    }

    @Test func theFirstWaitIsOneSecondEvenWithASmallerMaximum() {
        var b = ReconnectBackoff(max: .milliseconds(100))
        #expect(b.next(accepted: false) == .seconds(1))
        #expect(b.next(accepted: false) == .milliseconds(100))
    }

    /// The Wi‑Fi keep-alive goes through `any DeviceLink`: it must reach `WiFiLink.ping()`, not
    /// the protocol's no-op default (an unconnected WiFiLink's ping throws).
    @Test func keepAlivePingReachesWiFiLink() async {
        let link: any DeviceLink = WiFiLink(pinnedKey: P256.Signing.PrivateKey().publicKey)
        await #expect(throws: URLError.self) { try await link.ping() }
    }
}
