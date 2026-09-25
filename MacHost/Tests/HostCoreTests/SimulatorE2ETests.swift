import CryptoKit
import Foundation
import Testing
import WatchClawKit
@testable import HostCore

/// Manual end-to-end run against the watch app in the Simulator. Skipped unless enabled:
///
///   WATCHCLAW_E2E=/tmp/watchclaw-pair.txt swift test --filter SimulatorE2E
///   # then launch the watch app with the link written to that file:
///   xcrun simctl launch <watch> com.alannguyen.watchclaw.watch -pairURL "$(cat /tmp/watchclaw-pair.txt)"
///   # and tap "Deploy" on the watch within two minutes.
///
/// The test plays the Mac host: it approves the pairing itself and waits for the answer.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WATCHCLAW_E2E"] != nil))
struct SimulatorE2ETests {
    /// WATCHCLAW_E2E_PORT lets this run beside a real host that already owns the default port.
    static var port: UInt16 {
        ProcessInfo.processInfo.environment["WATCHCLAW_E2E_PORT"].flatMap(UInt16.init) ?? WiFiTransport.defaultPort
    }

    @Test func watchPairsReceivesPromptAndAnswers() async throws {
        let linkFile = try #require(ProcessInfo.processInfo.environment["WATCHCLAW_E2E"])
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
    ///   WATCHCLAW_E2E=/tmp/watchclaw-pair.txt swift test --filter moodTour
    /// idle (orange) → working (plasma) → prompt while working → answer it (purple) → idle.
    @Test func moodTour() async throws {
        let linkFile = try #require(ProcessInfo.processInfo.environment["WATCHCLAW_E2E"])
        let identity = Identity(privateKey: P256.Signing.PrivateKey())
        let hub = PromptHub()
        let activity = AgentActivity()
        let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "wc-e2e-\(UUID().uuidString)/devices.json"))
        let pairing = Pairing(identity: identity, port: WiFiTransport.defaultPort)
        let router = SessionRouter(identity: identity, hub: hub, activity: activity, registry: registry, pairing: pairing)
        let transport = WiFiTransport(router: router, identity: identity)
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
}
