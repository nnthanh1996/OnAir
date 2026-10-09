import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// Manual end-to-end run against the watch app in the Simulator. Skipped unless enabled:
///
///   ONAIR_E2E=/tmp/onair-pair.txt swift test --filter SimulatorE2E
///   # then launch the watch app with the link written to that file:
///   xcrun simctl launch <watch> com.alannguyen.onair.watch -pairURL "$(cat /tmp/onair-pair.txt)"
///   # and tap "Deploy" on the watch within two minutes.
///
/// The test plays the Mac host: it approves the pairing itself and waits for the answer.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ONAIR_E2E"] != nil))
struct SimulatorE2ETests {
    /// ONAIR_E2E_PORT lets this run beside a real host that already owns the default port.
    static var port: UInt16 {
        ProcessInfo.processInfo.environment["ONAIR_E2E_PORT"].flatMap(UInt16.init) ?? WiFiTransport.defaultPort
    }

    @Test func watchPairsReceivesPromptAndAnswers() async throws {
        let linkFile = try #require(ProcessInfo.processInfo.environment["ONAIR_E2E"])
        let identity = Identity(privateKey: P256.Signing.PrivateKey())
        let hub = PromptHub()
        let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "wc-e2e-\(UUID().uuidString)/devices.json"))
        let pairing = Pairing(identity: identity, port: Self.port)
        let router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: pairing)
        let transport = WiFiTransport(router: router, identity: identity, port: Self.port)
        router.start()
        try await transport.start()
        defer {
            transport.stop()
            router.stop()
        }

        try pairing.begin().url.absoluteString.write(toFile: linkFile, atomically: true, encoding: .utf8)
        print("E2E: pairing link written to \(linkFile)")

        #expect(await eventually({ pairing.awaitingApproval != nil }, timeout: .seconds(120)))
        print("E2E: approving \(pairing.awaitingApproval ?? "?")")
        pairing.decide(true)
        #expect(await eventually({ !registry.devices.isEmpty }, timeout: .seconds(10)))

        let prompt = try AskRequest(title: "Deploy to prod?", body: "From the E2E test",
                                    options: ["Deploy", "Cancel"], timeout: 120).prompt(source: "e2e")
        print("E2E: prompt posted; answer it on the watch")
        let outcome = await hub.post(prompt)
        print("E2E: outcome \(outcome)")
        #expect(outcome == .answered(Option(id: "1", label: "Deploy")))
        // Stay up briefly so the promptClosed broadcast reaches the watch before we stop.
        try await Task.sleep(for: .seconds(3))
    }

    /// Walks the watch's orb through every mood, for eyeballing (and screenshots):
    ///   ONAIR_E2E=/tmp/onair-pair.txt swift test --filter moodTour
    /// idle (orange) → working (plasma) → prompt while working → answer it (purple) → idle.
    @Test func moodTour() async throws {
        let linkFile = try #require(ProcessInfo.processInfo.environment["ONAIR_E2E"])
        let identity = Identity(privateKey: P256.Signing.PrivateKey())
        let hub = PromptHub()
        let activity = AgentActivity()
        let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "wc-e2e-\(UUID().uuidString)/devices.json"))
        // Not the default port: other apps (e.g. Brilliant) may hold it; the pairing link carries the port.
        let port: UInt16 = 47_833
        let pairing = Pairing(identity: identity, port: port)
        let router = SessionRouter(identity: identity, hub: hub, activity: activity, registry: registry, pairing: pairing)
        let transport = WiFiTransport(router: router, identity: identity, port: port)
        router.start()
        try await transport.start()
        defer {
            transport.stop()
            router.stop()
        }

        try pairing.begin().url.absoluteString.write(toFile: linkFile, atomically: true, encoding: .utf8)
        print("E2E: pairing link written to \(linkFile)")
        #expect(await eventually({ pairing.awaitingApproval != nil }, timeout: .seconds(120)))
        pairing.decide(true)
        #expect(await eventually({ !registry.devices.isEmpty }, timeout: .seconds(10)))

        print("E2E: idle"); try await Task.sleep(for: .seconds(8))
        // Show a real app's icon: Claude if installed, else Terminal.
        let app = SourceApps.resolve(bundleID: "com.anthropic.claudefordesktop") ?? SourceApps.resolve(bundleID: "com.apple.Terminal")
        activity.report(id: "e2e", working: true, app: app)
        print("E2E: working"); try await Task.sleep(for: .seconds(8))
        let prompt = try AskRequest(title: "Ship the release?", body: "All 42 tests passed. This deploys to production.",
                                    options: ["Ship it", "Wait", "Cancel"], timeout: 300).prompt(source: "claude", app: app)
        print("E2E: prompt posted; answer it on the watch")
        let outcome = await hub.post(prompt)
        print("E2E: outcome \(outcome)")
        activity.report(id: "e2e", working: false)
        print("E2E: idle again"); try await Task.sleep(for: .seconds(30))
    }

    /// Three questions waiting at once, for the vertical request pager:
    ///   ONAIR_E2E=/tmp/onair-pair.txt swift test --filter questionQueue
    /// Answer them on the watch (swipe up/down between them); the test ends when all are answered.
    @Test func questionQueue() async throws {
        let linkFile = try #require(ProcessInfo.processInfo.environment["ONAIR_E2E"])
        let identity = Identity(privateKey: P256.Signing.PrivateKey())
        let hub = PromptHub()
        let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "wc-e2e-\(UUID().uuidString)/devices.json"))
        // Not the default port: other apps (e.g. Brilliant) may hold it; the pairing link carries the port.
        let port: UInt16 = 47_833
        let pairing = Pairing(identity: identity, port: port)
        let router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: pairing)
        let transport = WiFiTransport(router: router, identity: identity, port: port)
        router.start()
        try await transport.start()
        defer {
            transport.stop()
            router.stop()
        }

        try pairing.begin().url.absoluteString.write(toFile: linkFile, atomically: true, encoding: .utf8)
        print("E2E: pairing link written to \(linkFile)")
        #expect(await eventually({ pairing.awaitingApproval != nil }, timeout: .seconds(120)))
        pairing.decide(true)
        #expect(await eventually({ !registry.devices.isEmpty }, timeout: .seconds(10)))
        try await Task.sleep(for: .seconds(3))

        let app = SourceApps.resolve(bundleID: "com.anthropic.claudefordesktop") ?? SourceApps.resolve(bundleID: "com.apple.Terminal")
        let requests = [
            AskRequest(title: "Ship the release?", body: "All 42 tests passed. This deploys to production.",
                       options: ["Ship it", "Wait", "Cancel"], timeout: 300),
            AskRequest(title: "Run DB migration?", body: "Adds 2 columns to orders. Takes about a minute.",
                       options: ["Run it", "Later"], timeout: 300),
            AskRequest(title: "Delete 14 stale branches?", options: ["Delete", "Keep"], timeout: 300, risk: .high),
        ]
        let prompts = try requests.map { try $0.prompt(source: "claude", app: app) }
        print("E2E: 3 prompts posted")
        let waits = prompts.map { prompt in Task { await hub.post(prompt) } }
        var outcomes: [PromptHub.Outcome] = []
        for wait in waits { outcomes.append(await wait.value) }
        print("E2E: outcomes \(outcomes)")
        try await Task.sleep(for: .seconds(5))
    }
}

/// Always-on phone-role run through the same router the simulator tests use: an approved phone gets the
/// feed, a watch in the same run gets none, and a phone's feedback reaches FeedEngine.feedback.
@MainActor
struct PhoneRoleE2ETests {
    @Test func phoneReceivesFeedWatchDoesNotAndFeedbackReachesEngine() async {
        let h = await Harness.paired(watch: true, phone: true)
        let learner = Learner(file: FileManager.default.temporaryDirectory
            .appending(path: "learner-\(UUID().uuidString)/feedback.json"))
        let engine = FeedEngine(settings: FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                reader: NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp")),
                                learner: learner, model: nil, publish: { _ in },
                                pollInterval: .seconds(3600), now: { .now }, publishInterval: .zero,
                                appName: { _ in nil })
        h.router.onFeedback = { [engine] id, signal in engine.feedback(itemId: id, signal: signal) }
        engine.start(hub: h.hub, activity: AgentActivity())
        defer { engine.stop() }

        let item = ActivityEvent(id: "e2e:1", source: .macApp, kind: .notification, bundleID: "com.apple.mail",
                                 appName: "Mail", sender: nil, title: "hi", body: "body", date: .now, grouped: 1)
        await engine.ingest([item])
        h.router.publishFeed(engine.snapshot())

        func feeds(_ d: RoleTestDevice) -> [[String]] {
            d.received.compactMap { if case .feed(_, let items) = $0 { items.map(\.id) } else { nil } }
        }
        #expect(await eventually { feeds(h.phone).contains { $0.contains("e2e:1") } })
        #expect(feeds(h.watch).isEmpty)

        h.phone.send(.feedback(itemId: "e2e:1", signal: .important))
        #expect(await eventually { learner.eventCount == 1 })
    }
}
