import CryptoKit
import Foundation
import Testing
import WatchClawKit
@testable import HostCore

@MainActor
struct AgentActivityTests {
    @Test func workingUntilEveryReporterIsIdle() {
        let activity = AgentActivity()
        activity.report(id: "a", working: true)
        activity.report(id: "b", working: true)
        activity.report(id: "a", working: false)
        #expect(activity.isWorking)
        activity.report(id: "b", working: false)
        #expect(!activity.isWorking)
    }

    @Test func idleForAnUnknownIdChangesNothing() {
        let activity = AgentActivity()
        activity.report(id: "a", working: true)
        activity.report(id: "other", working: false)
        #expect(activity.isWorking)
    }

    @Test func reportLapsesAfterTTL() async {
        let activity = AgentActivity(ttl: .milliseconds(100))
        activity.report(id: "a", working: true)
        #expect(activity.isWorking)
        #expect(await eventually { !activity.isWorking })
    }

    @Test func appIsTheLatestWorkingReporters() {
        let activity = AgentActivity()
        let claude = SourceApp(name: "Claude", icon: nil)
        let terminal = SourceApp(name: "Terminal", icon: nil)
        activity.report(id: "a", working: true, app: claude)
        activity.report(id: "b", working: true, app: terminal)
        #expect(activity.app == terminal)
        activity.report(id: "b", working: false)
        #expect(activity.app == claude)
        activity.report(id: "a", working: false)
        #expect(activity.app == nil)
    }

    @Test func changesAreStreamedOnlyOnFlips() async {
        let activity = AgentActivity()
        var changes = activity.changes().makeAsyncIterator()
        activity.report(id: "a", working: true)
        activity.report(id: "b", working: true) // still working: no event
        activity.report(id: "a", working: false)
        activity.report(id: "b", working: false)
        #expect(await changes.next() == true)
        #expect(await changes.next() == false)
    }
}

@MainActor
struct RouterActivityTests {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let activity = AgentActivity()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString)/devices.json"))
    let router: SessionRouter

    init() {
        router = SessionRouter(identity: identity, hub: PromptHub(), activity: activity, registry: registry,
                               pairing: Pairing(identity: identity, port: 0))
    }

    /// Pairs a device and authenticates it with a `sync`; returns what the Mac sent it.
    func connectedChannel() async throws -> FakeChannel {
        let key = P256.Signing.PrivateKey()
        try registry.add(publicKey: key.publicKey, name: "Watch", apnsToken: nil)
        let channel = FakeChannel()
        let session = router.open(channel)
        let frame = try Frame.seal(.sync, keyId: key.publicKey.keyId) { try key.signature(for: $0) }
        await router.receive(try frame.encoded(), from: session)
        return channel
    }

    func messages(_ channel: FakeChannel) -> [Message] {
        channel.sent.compactMap { try? Frame.decode($0).open(keyLookup: { _ in identity.publicKey }).message }
    }

    @Test func syncReportsCurrentActivity() async throws {
        activity.report(id: "a", working: true)
        let channel = try await connectedChannel()
        #expect(messages(channel).contains(.activity(working: true, app: nil)))
    }

    @Test func changesAreBroadcast() async throws {
        router.start()
        defer { router.stop() }
        let channel = try await connectedChannel()
        activity.report(id: "a", working: true)
        #expect(await eventually { messages(channel).contains(.activity(working: true, app: nil)) })
        activity.report(id: "a", working: false)
        #expect(await eventually { messages(channel).last == .activity(working: false, app: nil) })
    }
}

@MainActor
struct SourceAppsTests {
    @Test func installedAppResolvesToNameAndSmallIcon() throws {
        let app = try #require(SourceApps.resolve(bundleID: "com.apple.finder"))
        #expect(app.name == "Finder")
        let icon = try #require(app.icon)
        #expect(icon.count < 32 * 1024) // rides along in every frame; frames cap at 64 KB
    }

    @Test func unknownAppResolvesToNil() {
        #expect(SourceApps.resolve(bundleID: "com.example.not-installed") == nil)
        #expect(SourceApps.resolve(bundleID: nil) == nil)
    }
}
