import CryptoKit
import Foundation
import Testing
import OnAirKit
@testable import HostCore

/// One sample of every `Message` case.
let everyMessage: [Message] = [
    .register(publicKey: Data(), deviceName: "x", pairingToken: "t", apnsToken: nil, role: .watch),
    .ask(id: UUID(), text: "open notes"),
    .confirm(askId: UUID(), approve: false),
    .choose(promptId: UUID(), optionId: "1"),
    .sync,
    .pushToken(Data(repeating: 7, count: 32)),
    .unpair,
    .feedback(itemId: "a", signal: .important),
    .watchCodeRequest,
    .registered,
    .prompt(makePrompt()),
    .promptClosed(id: UUID(), reason: .answered),
    .thinking(askId: UUID()),
    .answer(askId: UUID(), reply: VoiceReply(speech: "x")),
    .activity(working: false, app: nil),
    .result(ok: true, message: "x"),
    .error(code: "x", message: "y"),
    .feed(version: 1, items: []),
    .watchCode(token: "t", expiresAt: .now),
]

/// The role matrix, written out independently of `RolePolicy`: who may send each message.
/// No `default:`, so a new `Message` case doesn't compile until it has a row here too.
func expectedVerdict(_ message: Message, from role: DeviceRole?) -> RolePolicy.Verdict {
    switch message {
    case .sync, .unpair:
        return .allowed
    case .choose, .pushToken:
        return role == .watch ? .allowed : .wrongRole
    case .feedback, .watchCodeRequest:
        return role == .phone ? .allowed : .wrongRole
    case .ask, .confirm:
        return role == nil ? .wrongRole : .allowed
    case .register, .registered, .prompt, .promptClosed, .thinking, .answer, .activity, .result, .error,
         .feed, .watchCode:
        return .unexpected
    }
}

func expectedAudience(_ message: Message) -> DeviceRole? {
    switch message {
    case .prompt, .promptClosed, .activity: .watch
    case .feed: .phone
    case .register, .ask, .confirm, .choose, .sync, .pushToken, .unpair, .feedback, .watchCodeRequest,
         .registered, .thinking, .answer, .result, .error, .watchCode: nil
    }
}

struct RolePolicyTests {
    @Test(arguments: [DeviceRole.watch, .phone, nil])
    func policyMatchesTheMatrix(role: DeviceRole?) {
        for message in everyMessage {
            #expect(RolePolicy.check(message, from: role) == expectedVerdict(message, from: role), "\(message)")
        }
    }

    @Test func broadcastAudiences() {
        for message in everyMessage {
            #expect(RolePolicy.audience(of: message) == expectedAudience(message), "\(message)")
        }
    }

    @Test func onlyWatchesArePushed() {
        #expect(RolePolicy.receivesPush(.watch))
        #expect(!RolePolicy.receivesPush(.phone))
    }

    @Test func missingRoleMeansWatch() {
        #expect(DeviceRole.legacyDefault == .watch)
    }
}

/// The same matrix end to end: every message from a real paired watch and phone, through the
/// router, answered `wrong_role`, `unexpected` or handled.
@MainActor
struct RoleMatrixRoutingTests {
    /// Sends `message` signed by `device` and waits until the router has handled it.
    func deliver(_ message: Message, from device: RoleTestDevice, to router: SessionRouter) async throws {
        let frame = try Frame.seal(message, keyId: device.key.publicKey.keyId) { try device.key.signature(for: $0) }
        await router.receive(try frame.encoded(), from: device.session)
    }

    @Test(arguments: [DeviceRole.watch, .phone])
    func everyMessageFromEveryRole(role: DeviceRole) async throws {
        for message in everyMessage {
            // A fresh pairing each time: `unpair` revokes the device.
            let h = Harness()
            let device = await h.connect(role: role)
            try await deliver(message, from: device, to: h.router)

            let wrongRole = device.receivedError(code: "wrong_role")
            let unexpected = device.receivedError(code: "unexpected")
            switch expectedVerdict(message, from: role) {
            case .allowed: #expect(!wrongRole && !unexpected, "\(role) \(message)")
            case .wrongRole: #expect(wrongRole && !unexpected, "\(role) \(message)")
            case .unexpected: #expect(unexpected && !wrongRole, "\(role) \(message)")
            }
        }
    }

    @Test func phoneRegisteringWithAPushTokenKeepsNone() async throws {
        let h = Harness()
        let phone = RoleTestDevice(router: h.router, macKey: h.identity.publicKey)
        phone.send(.register(publicKey: phone.key.publicKey.x963Representation, deviceName: "Phone",
                             pairingToken: h.pairing.begin().token, apnsToken: Data(repeating: 1, count: 32), role: .phone))
        #expect(await eventually { h.pairing.awaitingApproval != nil })
        h.pairing.decide(true)
        #expect(await eventually { phone.received.contains(.registered) })
        let device = try #require(h.registry.devices.first)
        #expect(device.role == .phone)
        #expect(device.apnsToken == nil)
    }

    @Test func watchRegisteringWithAPushTokenKeepsIt() async throws {
        let h = Harness()
        let watch = RoleTestDevice(router: h.router, macKey: h.identity.publicKey)
        let token = Data(repeating: 2, count: 32)
        watch.send(.register(publicKey: watch.key.publicKey.x963Representation, deviceName: "Watch",
                             pairingToken: h.pairing.begin().token, apnsToken: token, role: nil))
        #expect(await eventually { h.pairing.awaitingApproval != nil })
        #expect(h.pairing.awaitingRole == .watch) // no role: a watch from before roles
        h.pairing.decide(true)
        #expect(await eventually { watch.received.contains(.registered) })
        #expect(h.registry.devices.first?.apnsToken == token)
    }
}
