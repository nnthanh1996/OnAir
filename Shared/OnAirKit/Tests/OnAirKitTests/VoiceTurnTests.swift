import Foundation
import Testing
@testable import OnAirKit

/// Stands in for the Mac session: records what was sent and can answer right away.
@MainActor
final class VoiceWire {
    var sent: [Message] = []
    var reply: ((Message) -> VoiceReply?)?
    var failSend = false
    var loseOnConfirm = false
    /// Whether the link is up; the turn waits for it before each send.
    var connected = true
    weak var turn: VoiceTurn?

    /// The Mac asks "Open Notes?" and then never answers the confirm.
    static let confirmThenSilence: (Message) -> VoiceReply? = { message in
        guard case .ask = message else { return nil }
        return VoiceReply(speech: "Open Notes?", next: .confirm)
    }

    func send(_ message: Message) async throws {
        sent.append(message)
        if failSend { throw URLError(.notConnectedToInternet) }
        if case .confirm = message, loseOnConfirm { turn?.connectionLost(); return }
        guard let reply = reply?(message) else { return }
        switch message {
        case .ask(let id, _), .confirm(let id, _): _ = turn?.deliver(askId: id, reply: reply)
        default: break
        }
    }
}

@MainActor
struct VoiceTurnTests {
    static let fast = VoiceTurn.Budgets(connect: .milliseconds(50), answer: .milliseconds(150), final: .milliseconds(150))

    func turn(_ wire: VoiceWire, paired: Bool = true, connected: Bool = true) -> VoiceTurn {
        let turn = VoiceTurn(send: { try await wire.send($0) }, isPaired: { paired },
                             waitUntilConnected: { _ in connected && wire.connected }, budgets: Self.fast)
        wire.turn = turn
        return turn
    }

    @Test func emptyRequestIsUnclearWithoutSending() async {
        let wire = VoiceWire()
        #expect(await turn(wire).start("   ") == .speak(VoiceLines.unclear))
        #expect(wire.sent.isEmpty)
    }

    @Test func notPairedSaysSo() async {
        let wire = VoiceWire()
        #expect(await turn(wire, paired: false).start("what's waiting") == .speak(VoiceLines.notPaired))
        #expect(wire.sent.isEmpty)
    }

    @Test func noConnectionIsUnreachable() async {
        let wire = VoiceWire()
        let turn = turn(wire, connected: false)
        #expect(await turn.start("what's waiting") == .speak(VoiceLines.unreachable))
        #expect(!turn.isActive)
    }

    @Test func sendFailureIsUnreachable() async {
        let wire = VoiceWire()
        wire.failSend = true
        #expect(await turn(wire).start("what's waiting") == .speak(VoiceLines.unreachable))
    }

    @Test func requestIsTrimmedAndCappedAt500() async {
        let wire = VoiceWire()
        wire.reply = { _ in VoiceReply(speech: "ok") }
        _ = await turn(wire).start("  " + String(repeating: "a", count: 600) + "  ")
        guard case .ask(_, let text) = wire.sent.first else { Issue.record("no ask sent"); return }
        #expect(text.count == 500)
    }

    /// The reply arrives while `send` is still running: the turn must already be listening.
    @Test func answerDuringSendIsHeard() async {
        let wire = VoiceWire()
        wire.reply = { _ in VoiceReply(speech: "Nothing is waiting.") }
        let turn = turn(wire)
        #expect(await turn.start("what's waiting") == .speak("Nothing is waiting."))
        #expect(!turn.isActive)
    }

    @Test func slowMacSaysStillThinking() async {
        let wire = VoiceWire()
        #expect(await turn(wire).start("what's waiting") == .speak(VoiceLines.stillThinking))
    }

    @Test func lateAnswerIsNotDelivered() async {
        let wire = VoiceWire()
        let turn = turn(wire)
        _ = await turn.start("what's waiting")
        guard case .ask(let askId, _) = wire.sent.first else { Issue.record("no ask sent"); return }
        #expect(!turn.deliver(askId: askId, reply: VoiceReply(speech: "Nothing is waiting.")))
    }

    @Test func otherRepliesBecomeSteps() async {
        let wire = VoiceWire()
        let promptId = UUID()
        wire.reply = { _ in VoiceReply(speech: "That one's risky. Approve it on your watch.", next: .approveOnWatch(promptId: promptId)) }
        #expect(await turn(wire).start("delete it") ==
                .approveOnWatch(promptId: promptId, speech: "That one's risky. Approve it on your watch."))

        wire.reply = { _ in VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain"))) }
        #expect(await turn(wire).start("use rain") == .directive(.setTheme(name: "Rain"), speech: "Switched to Rain."))
    }

    @Test func staysActiveUntilConfirmed() async {
        let wire = VoiceWire()
        wire.reply = { message in
            guard case .ask = message else { return VoiceReply(speech: "Done: Open Notes") }
            return VoiceReply(speech: "Open Notes?", next: .confirm)
        }
        let turn = turn(wire)
        guard case .confirm(let askId, let speech) = await turn.start("open notes") else {
            Issue.record("expected a confirm step"); return
        }
        #expect(speech == "Open Notes?")
        #expect(turn.isActive) // the app keeps its connection while Siri asks
        #expect(await turn.confirm(askId: askId, approve: true) == "Done: Open Notes")
        #expect(!turn.isActive)
        #expect(wire.sent.last == .confirm(askId: askId, approve: true))
    }

    @Test func declineSaysCancelledEvenWithoutAReply() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await turn.confirm(askId: askId, approve: false) == VoiceLines.cancelled)
        #expect(wire.sent.last == .confirm(askId: askId, approve: false))
    }

    /// Siri gave up on "Approve?": the turn ends without sending a "no", so the question stays waiting.
    @Test func abandonedConfirmSendsNothing() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(turn.isActive)
        turn.abandon()
        #expect(!turn.isActive)
        #expect(!wire.sent.contains { if case .confirm = $0 { true } else { false } })
    }

    /// "Approved" is only ever the Mac's own words: with no reply, Siri can't know it ran.
    static func neverClaimsApproval(_ line: String) -> Bool { !line.contains("Approved") }

    @Test func unansweredApprovalNeverSaysApproved() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        let line = await turn.confirm(askId: askId, approve: true)
        #expect(line == VoiceLines.noAnswer)
        #expect(Self.neverClaimsApproval(line))
    }

    @Test func connectionLostAfterApprovingNeverSaysApproved() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        wire.loseOnConfirm = true
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        let line = await turn.confirm(askId: askId, approve: true)
        #expect(line == VoiceLines.noAnswer)
        #expect(Self.neverClaimsApproval(line))
        #expect(!turn.isActive)
    }

    /// The link dropped while Siri asked "Approve?" (Bluetooth handing over to Wi-Fi): the confirm
    /// never left the device, so the question is still waiting.
    @Test func confirmThatCannotBeSentIsNotApproved() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        wire.failSend = true
        let line = await turn.confirm(askId: askId, approve: true)
        #expect(line == VoiceLines.notDelivered)
        #expect(Self.neverClaimsApproval(line))
        #expect(!turn.isActive)
    }

    @Test func confirmWaitsForTheLinkAndGivesUpWithoutSending() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        wire.connected = false
        #expect(await turn.confirm(askId: askId, approve: true) == VoiceLines.notDelivered)
        #expect(!wire.sent.contains(.confirm(askId: askId, approve: true)))
    }

    /// The Mac didn't know the askId (expired, or never confirmable): it says so by askId.
    @Test func expiredConfirmIsSpokenNotApproved() async {
        let wire = VoiceWire()
        wire.reply = { message in
            guard case .ask = message else { return VoiceReply(speech: VoiceLines.expired) }
            return VoiceReply(speech: "Open Notes?", next: .confirm)
        }
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await turn.confirm(askId: askId, approve: true) == VoiceLines.expired)
    }

    /// The ask's own send fails after its answer arrived: that must not end the confirm's wait.
    @Test func lateAskSendFailureDoesNotEndTheConfirm() async {
        let turn = Box<VoiceTurn?>(nil)
        let voice = VoiceTurn(
            send: { message in
                switch message {
                case .ask(let id, _):
                    turn.value?.deliver(askId: id, reply: VoiceReply(speech: "Open Notes?", next: .confirm))
                    try await Task.sleep(for: .milliseconds(50))
                    throw URLError(.networkConnectionLost)
                case .confirm(let id, _):
                    try await Task.sleep(for: .milliseconds(150))
                    turn.value?.deliver(askId: id, reply: VoiceReply(speech: "Done: Open Notes"))
                default: break
                }
            },
            isPaired: { true }, waitUntilConnected: { _ in true },
            budgets: VoiceTurn.Budgets(connect: .milliseconds(50), answer: .seconds(1), final: .seconds(1)))
        turn.value = voice
        guard case .confirm(let askId, _) = await voice.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await voice.confirm(askId: askId, approve: true) == "Done: Open Notes")
    }
}

/// Lets a @MainActor closure refer to something set after it was made.
@MainActor
final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
