import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// In-memory transport: records every Frame the Mac sends, verified against the Mac's key.
@MainActor
final class MemoryChannel: FrameChannel {
    let kind: LinkKind = .wifi
    private(set) var sent: [Data] = []
    func send(_ data: Data, then: (@Sendable () -> Void)?) { sent.append(data); then?() }
    func close() {}
}

/// Plays one device (watch or phone) against a router over a MemoryChannel.
@MainActor
final class RoleTestDevice {
    let key: P256.Signing.PrivateKey
    let channel = MemoryChannel()
    let session: SessionRouter.Session
    let router: SessionRouter
    let macKey: P256.Signing.PublicKey

    init(router: SessionRouter, macKey: P256.Signing.PublicKey, key: P256.Signing.PrivateKey = .init()) {
        self.router = router
        self.macKey = macKey
        self.key = key
        session = router.open(channel)
    }

    /// The same paired device on a new connection, as when Bluetooth hands over to Wi-Fi.
    func reconnected() -> RoleTestDevice {
        router.closed(session)
        return RoleTestDevice(router: router, macKey: macKey, key: key)
    }

    var received: [Message] {
        channel.sent.compactMap { data in
            try? Frame.decode(data).open { [macKey] in $0 == macKey.keyId ? macKey : nil }.message
        }
    }

    func send(_ message: Message) {
        guard let frame = try? Frame.seal(message, keyId: key.publicKey.keyId, sign: { try key.signature(for: $0) }),
              let data = try? frame.encoded() else { return }
        Task { await router.receive(data, from: session) }
    }

    func register(role: DeviceRole, token: String) {
        send(.register(publicKey: key.publicKey.x963Representation, deviceName: "Test \(role)",
                       pairingToken: token, apnsToken: nil, role: role))
    }

    func receivedError(code: String) -> Bool {
        received.contains { if case .error(let c, _) = $0 { c == code } else { false } }
    }
}

extension PromptHub {
    func postDetached(_ prompt: Prompt) { Task { _ = await post(prompt) } }
}

extension Harness {
    /// A desk whose model always proposes "Open Notes".
    func enableVoice() {
        router.voiceDesk = VoiceDesk(
            hub: hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { _, _ in Plan(summary: "Open Notes", steps: [ActionStep(action: .openApp, argument: "Notes")], risk: .low) },
            execute: { _ in (true, "Done") }, shortcuts: { [] })
    }
}

extension RoleTestDevice {
    var answers: [VoiceReply] {
        received.compactMap { if case .answer(_, let reply) = $0 { reply } else { nil } }
    }
}

@MainActor
struct Harness {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let hub = PromptHub()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-roles-\(UUID().uuidString)/devices.json"))
    let pairing: Pairing
    let router: SessionRouter
    var watch: RoleTestDevice!
    var phone: RoleTestDevice!

    init() {
        pairing = Pairing(identity: identity, port: 0)
        router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: pairing)
        router.start()
    }

    func connect(role: DeviceRole) async -> RoleTestDevice {
        let device = registerNewDevice(role: role)
        _ = await eventually { pairing.awaitingApproval != nil }
        pairing.decide(true)
        _ = await eventually { device.received.contains(.registered) }
        return device
    }

    func registerNewDevice(role: DeviceRole) -> RoleTestDevice {
        let device = RoleTestDevice(router: router, macKey: identity.publicKey)
        device.register(role: role, token: pairing.offer?.token ?? pairing.begin().token)
        return device
    }

    static func paired(watch: Bool, phone: Bool) async -> Harness {
        var h = Harness()
        if watch { h.watch = await h.connect(role: .watch) }
        if phone { h.phone = await h.connect(role: .phone) }
        return h
    }
}

@MainActor
struct RoleRoutingTests {
    @Test func oldDevicesJSONLoadsAsWatch() throws {
        let json = #"[{"keyId":"k","name":"W","publicKey":"AQ==","pairedAt":0}]"#
        let devices = try JSONDecoder().decode([Device].self, from: Data(json.utf8))
        #expect(devices[0].role == .watch)
    }

    @Test func promptsGoToWatchesOnly() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.hub.postDetached(makePrompt())
        #expect(await eventually { h.watch.received.contains { if case .prompt = $0 { true } else { false } } })
        #expect(!h.phone.received.contains { if case .prompt = $0 { true } else { false } })
    }

    @Test func feedGoesToPhonesOnly() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.router.publishFeed(.feed(version: 1, items: []))
        #expect(await eventually { h.phone.received.contains(.feed(version: 1, items: [])) })
        #expect(!h.watch.received.contains(.feed(version: 1, items: [])))
    }

    @Test func phoneSyncReturnsFeedEvenWhenEmpty() async {
        let h = await Harness.paired(watch: false, phone: true)
        h.router.feedProvider = { .feed(version: 0, items: []) }
        h.phone.send(.sync)
        #expect(await eventually { h.phone.received.contains(.feed(version: 0, items: [])) })
    }

    @Test func watchSyncNeverGetsFeed() async {
        let h = await Harness.paired(watch: true, phone: false)
        h.router.feedProvider = { .feed(version: 9, items: []) }
        h.watch.send(.sync)
        #expect(await eventually { h.watch.received.contains { if case .activity = $0 { true } else { false } } })
        #expect(!h.watch.received.contains(.feed(version: 9, items: [])))
    }

    @Test func feedbackFromPhoneIsDeliveredFromWatchRefused() async {
        let h = await Harness.paired(watch: true, phone: true)
        var got: [(String, FeedSignal)] = []
        h.router.onFeedback = { got.append(($0, $1)) }
        h.phone.send(.feedback(itemId: "gone", signal: .important)) // unknown/aged-out id is still just forwarded
        h.watch.send(.feedback(itemId: "a", signal: .important))
        #expect(await eventually { got.count == 1 })
        #expect(await eventually { h.watch.received.contains { if case .error(let c, _) = $0 { c == "wrong_role" } else { false } } })
        #expect(got[0].0 == "gone")
    }

    @Test func phoneCannotAnswerApprovals() async {
        let h = await Harness.paired(watch: false, phone: true)
        let p = makePrompt(); h.hub.postDetached(p)
        h.phone.send(.choose(promptId: p.id, optionId: "1"))
        #expect(await eventually { h.phone.received.contains { if case .error(let c, _) = $0 { c == "wrong_role" } else { false } } })
        #expect(h.hub.pending.map(\.id) == [p.id])
    }

    @Test func phoneMayAsk() async {
        let h = await Harness.paired(watch: false, phone: true)
        h.enableVoice()
        h.phone.send(.ask(id: UUID(), text: "open notes"))
        #expect(await eventually { h.phone.answers == [VoiceReply(speech: "Open Notes?", next: .confirm)] })
    }

    @Test func riskyVoiceRequestWaitsForATapOnTheWatch() async throws {
        let h = await Harness.paired(watch: true, phone: false)
        let ran = Box(false) // `Box` is in ModelStageTests.swift; a @MainActor closure can't change a captured var
        h.router.voiceDesk = VoiceDesk(
            hub: h.hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { _, _ in Plan(summary: "Run Wipe", steps: [ActionStep(action: .runShortcut, argument: "Wipe")], risk: .high) },
            execute: { _ in
                ran.value = true
                return (true, "Done")
            },
            shortcuts: { [] })
        let askId = UUID()
        h.watch.send(.ask(id: askId, text: "run wipe"))

        #expect(await eventually { h.watch.answers.count == 1 })
        let card = try #require(h.hub.pending.first)
        #expect(h.watch.answers == [VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                               next: .approveOnWatch(promptId: card.id))])
        // Siri can't approve it by voice; the refusal carries the askId so the watch never claims approval.
        h.watch.send(.confirm(askId: askId, approve: true))
        #expect(await eventually { h.watch.received.contains(.answer(askId: askId, reply: VoiceReply(speech: VoiceLines.expired))) })
        #expect(!ran.value)
        // A tap on the watch can.
        h.watch.send(.choose(promptId: card.id, optionId: "approve"))
        #expect(await eventually { ran.value })
    }

    @Test func confirmOnlyForOwnAsk() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.enableVoice()
        let id = UUID()
        h.watch.send(.ask(id: id, text: "open notes"))
        #expect(await eventually { !h.watch.answers.isEmpty })
        h.phone.send(.confirm(askId: id, approve: true))
        #expect(await eventually { h.phone.received.contains(.answer(askId: id, reply: VoiceReply(speech: VoiceLines.expired))) })
        #expect(h.hub.pending.count == 1) // still waiting for the watch's own "yes"
    }

    /// The watch's link is replaced while Siri asks "Approve?": its "yes" on the new link still counts.
    @Test func confirmFollowsTheDeviceAcrossConnections() async {
        let h = await Harness.paired(watch: true, phone: false)
        let ran = Box(false)
        h.router.voiceDesk = VoiceDesk(
            hub: h.hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { _, _ in Plan(summary: "Open Notes", steps: [ActionStep(action: .openApp, argument: "Notes")], risk: .low) },
            execute: { _ in
                ran.value = true
                return (true, "Done")
            },
            shortcuts: { [] })
        let id = UUID()
        h.watch.send(.ask(id: id, text: "open notes"))
        #expect(await eventually { !h.watch.answers.isEmpty })

        let watch = h.watch.reconnected()
        watch.send(.confirm(askId: id, approve: true))
        #expect(await eventually { watch.received.contains(.answer(askId: id, reply: VoiceReply(speech: "Done"))) })
        #expect(ran.value)
    }

    @Test func unknownConfirmIsAnsweredByAskId() async {
        let h = await Harness.paired(watch: true, phone: false)
        h.enableVoice()
        let id = UUID()
        h.watch.send(.confirm(askId: id, approve: true))
        #expect(await eventually { h.watch.received.contains(.answer(askId: id, reply: VoiceReply(speech: VoiceLines.expired))) })
        #expect(!h.watch.receivedError(code: "confirm"))
    }

    @Test func answerGoesOnlyToTheAskingSession() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.enableVoice()
        h.phone.send(.ask(id: UUID(), text: "open notes"))
        #expect(await eventually { !h.phone.answers.isEmpty })
        #expect(h.watch.answers.isEmpty)
    }

    @Test func phoneGetsWatchCodeAndSecondRegistrationNeedsItsOwnApproval() async {
        let h = await Harness.paired(watch: false, phone: true)
        h.phone.send(.watchCodeRequest)
        #expect(await eventually { h.phone.received.contains { if case .watchCode = $0 { true } else { false } } })
        // Two registrations at once: the second is refused while the first approval is pending.
        let first = h.registerNewDevice(role: .watch), second = h.registerNewDevice(role: .watch)
        #expect(await eventually { second.receivedError(code: "pairing_busy") || first.receivedError(code: "pairing_busy") })
    }
}

@MainActor
struct PairingRoleTests {
    @Test func approvalPromptNamesTheClaimedRole() async {
        let h = Harness()
        _ = h.registerNewDevice(role: .phone)
        #expect(await eventually { h.pairing.awaitingApproval != nil })
        #expect(h.pairing.awaitingRole == .phone)
        h.pairing.decide(false)
        #expect(h.pairing.awaitingRole == nil)
        _ = h.registerNewDevice(role: .watch)
        #expect(await eventually { h.pairing.awaitingApproval != nil })
        #expect(h.pairing.awaitingRole == .watch)
        h.pairing.decide(false)
    }
}
