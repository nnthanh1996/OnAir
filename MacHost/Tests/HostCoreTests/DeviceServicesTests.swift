import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// The production device graph, built as the app builds it but with a scratch `UserDefaults`,
/// no Bluetooth, no push credentials and a feed that never reads the real notification database.
@MainActor
struct DeviceServicesTests {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let hub = PromptHub()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-services-\(UUID().uuidString)/devices.json"))
    let defaults = UserDefaults(suiteName: "wc-services-\(UUID().uuidString)")!

    func feed() -> FeedEngine {
        FeedEngine(settings: FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                   reader: NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp")),
                   learner: Learner(file: FileManager.default.temporaryDirectory
                       .appending(path: "learner-\(UUID().uuidString)/feedback.json")),
                   model: nil, publish: { _ in }, pollInterval: .seconds(3600))
    }

    func services(feed: FeedEngine? = nil, voiceDesk: VoiceDesk? = nil, fallbacks: [UInt16] = [0]) -> DeviceServices {
        DeviceServices(identity: identity, hub: hub, activity: AgentActivity(), registry: registry,
                       feed: feed, voiceDesk: voiceDesk, pushCredentials: { nil },
                       defaults: defaults, fallbacks: fallbacks, bluetooth: false)
    }

    /// Binds any free port with a throwaway listener, which keeps holding it.
    func occupiedPort() async throws -> (UInt16, WiFiTransport) {
        let pairing = Pairing(identity: identity, port: 0)
        let router = SessionRouter(identity: identity, hub: PromptHub(), registry: registry, pairing: pairing)
        let holder = WiFiTransport(router: router, identity: identity, port: 0)
        return (try await holder.start(), holder)
    }

    @Test func preferredPortIsTheSavedOneElseTheDefault() {
        #expect(DeviceServices.preferredPort(saved: 0) == WiFiTransport.defaultPort)
        #expect(DeviceServices.preferredPort(saved: 50_000) == 50_000)
        #expect(DeviceServices.preferredPort(saved: 70_000) == WiFiTransport.defaultPort)
        #expect(DeviceServices.preferredPort(saved: -1) == WiFiTransport.defaultPort)
    }

    @Test func portProblemOnlyWhenTheBoundPortMoved() {
        #expect(DeviceServices.portProblem(preferred: 47_823, bound: 47_823) == nil)
        #expect(DeviceServices.portProblem(preferred: 47_823, bound: 47_824)
            == "Port 47823 is in use by another app, so OnAir is using port 47824. Pair your watch again.")
        #expect(DeviceServices.wifiPortKey == "wifiPort")
    }

    @Test func builtFromTheSavedPortWithTheMacFingerprint() {
        defaults.set(50_123, forKey: "wifiPort")
        let services = services()
        #expect(services.pairing.port == 50_123)
        #expect(services.macFingerprint == identity.publicKey.fingerprint)
        #expect(services.wifiPort == nil)
        #expect(services.bluetooth == nil)
    }

    @Test func listenedIsNilBeforeStart() async {
        #expect(await services().listened() == nil)
    }

    @Test func aTakenPortFallsBackAndSaysSo() async throws {
        let (taken, holder) = try await occupiedPort()
        defer { holder.stop() }
        defaults.set(Int(taken), forKey: "wifiPort")
        let services = services(fallbacks: [0])
        services.start()
        defer { services.stop() }
        let result = try #require(await services.listened())
        let bound = try #require(result.port)
        #expect(bound != taken)
        #expect(result.problem == DeviceServices.portProblem(preferred: taken, bound: bound))
        #expect(services.pairing.port == bound)
        #expect(services.wifiPort == bound)
        #expect(defaults.integer(forKey: "wifiPort") == Int(bound))
    }

    @Test func aTakenPortWithNoFallbackFails() async throws {
        let (taken, holder) = try await occupiedPort()
        defer { holder.stop() }
        defaults.set(Int(taken), forKey: "wifiPort")
        let services = services(fallbacks: [])
        services.start()
        defer { services.stop() }
        let result = try #require(await services.listened())
        #expect(result.port == nil)
        #expect(result.problem?.hasPrefix("Wi‑Fi listener failed: ") == true)
        #expect(services.wifiPort == nil)
        #expect(defaults.integer(forKey: "wifiPort") == Int(taken))
    }

    @Test func wiresTheFeedAndVoiceIntoTheRouter() async {
        let feed = feed()
        let desk = VoiceDesk(hub: hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
                             propose: { _, _ in Plan(summary: "", steps: [], risk: .low) },
                             execute: { _ in (true, "") }, shortcuts: { [] })
        let services = services(feed: feed, voiceDesk: desk)
        #expect(services.router.voiceDesk === desk)
        #expect(services.router.onFeedback != nil)
        #expect(services.router.feedProvider?() == feed.snapshot())

        // A paired phone's sync is answered from the feed, through the services' own pairing.
        let phone = RoleTestDevice(router: services.router, macKey: identity.publicKey)
        phone.register(role: .phone, token: services.pairing.begin().token)
        #expect(await eventually { services.pairing.awaitingApproval != nil })
        services.pairing.decide(true)
        #expect(await eventually { phone.received.contains(.registered) })
        phone.send(.sync)
        #expect(await eventually { phone.received.contains(feed.snapshot()) })
    }

    @Test func withoutAFeedPhonesGetNoFeedProvider() {
        let services = services()
        #expect(services.router.feedProvider == nil)
        #expect(services.router.onFeedback == nil)
        #expect(services.router.voiceDesk == nil)
    }
}
