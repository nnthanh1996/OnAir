import Foundation

/// The device side of one spoken request: send it to the Mac, wait a bounded time for the
/// answer, and turn that into what Siri does next. Used by the watch and the iPhone.
@MainActor
public final class VoiceTurn {
    public struct Budgets: Sendable {
        public var connect: Duration
        public var answer: Duration
        public var final: Duration

        public init(connect: Duration, answer: Duration, final: Duration) {
            self.connect = connect
            self.answer = answer
            self.final = final
        }

        public static let standard = Budgets(connect: .seconds(4), answer: .seconds(8), final: .seconds(8))
        /// What the Mac allows itself for a confirm relayed from a device: a second less than the
        /// device waits, so the Mac's own "still running" line reaches Siri in time.
        public static let relayed = Budgets(connect: .seconds(4), answer: .seconds(7), final: .seconds(7))
    }

    public enum Step: Equatable, Sendable {
        case speak(String)
        /// Siri asks `speech`; call `confirm(askId:approve:)` with the answer.
        case confirm(askId: UUID, speech: String)
        case approveOnWatch(promptId: UUID?, speech: String)
        /// The app does `directive`, then Siri says `speech`.
        case directive(DeviceDirective, speech: String)
    }

    /// True from sending a request until Siri's last line, including the "Approve?" gap,
    /// so the app keeps its connection open while Siri has it in the background.
    public private(set) var isActive = false

    private enum Outcome {
        /// `notSent`: the message never left the device. `lost`: it did, then the link dropped.
        case reply(VoiceReply), timedOut, lost, notSent
        var isTimeout: Bool { if case .timedOut = self { true } else { false } }
    }

    private let send: @MainActor (Message) async throws -> Void
    private let isPaired: @MainActor () -> Bool
    private let waitUntilConnected: @MainActor (Duration) async -> Bool
    private let budgets: Budgets
    /// `exchange` tells a request's wait from its confirm's, which share an askId.
    private var waiting: (askId: UUID, exchange: Int, continuation: CheckedContinuation<Outcome, Never>)?
    private var exchanges = 0
    private var timer: Task<Void, Never>?

    public init(send: @escaping @MainActor (Message) async throws -> Void,
                isPaired: @escaping @MainActor () -> Bool,
                waitUntilConnected: @escaping @MainActor (Duration) async -> Bool,
                budgets: Budgets = .standard) {
        self.send = send
        self.isPaired = isPaired
        self.waitUntilConnected = waitUntilConnected
        self.budgets = budgets
    }

    public func start(_ request: String) async -> Step {
        let text = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !text.isEmpty else { return .speak(VoiceLines.unclear) }
        guard isPaired() else { return .speak(VoiceLines.notPaired) }
        isActive = true
        guard await waitUntilConnected(budgets.connect) else {
            isActive = false
            return .speak(VoiceLines.unreachable)
        }
        let askId = UUID()
        let outcome = await exchange(.ask(id: askId, text: text), askId: askId, within: budgets.answer)
        guard case .reply(let reply) = outcome else {
            isActive = false
            return .speak(outcome.isTimeout ? VoiceLines.stillThinking : VoiceLines.unreachable)
        }
        switch reply.next {
        case .confirm:
            return .confirm(askId: askId, speech: reply.speech) // still active until `confirm`
        case .done:
            isActive = false
            return .speak(reply.speech)
        case .approveOnWatch(let promptId):
            isActive = false
            return .approveOnWatch(promptId: promptId, speech: reply.speech)
        case .directive(let directive):
            isActive = false
            return .directive(directive, speech: reply.speech)
        }
    }

    /// Sends the user's answer to "Approve?" and returns Siri's last line. Only the Mac's reply
    /// can say something was approved: without one, Siri never claims it.
    public func confirm(askId: UUID, approve: Bool) async -> String {
        defer { isActive = false }
        // The link may have been replaced while Siri asked; the Mac knows this device on any link.
        guard await waitUntilConnected(budgets.connect) else { return VoiceLines.notDelivered }
        switch await exchange(.confirm(askId: askId, approve: approve), askId: askId, within: budgets.final) {
        case .reply(let reply): return reply.speech
        case .notSent: return VoiceLines.notDelivered
        case .timedOut, .lost: return approve ? VoiceLines.noAnswer : VoiceLines.cancelled
        }
    }

    /// Siri gave up on "Approve?" (dismissed, or no answer): the turn ends here without sending
    /// anything, so the question stays waiting until it expires. Only an explicit "No" denies.
    public func abandon() {
        isActive = false
    }

    /// Hands the Mac's `.answer` to the waiting request. False when nothing waits for it (it
    /// came after Siri gave up), so the app can show it another way.
    @discardableResult
    public func deliver(askId: UUID, reply: VoiceReply) -> Bool {
        finish(askId, .reply(reply))
    }

    /// The session dropped: whatever is waiting ends now instead of at its budget.
    public func connectionLost() {
        if let waiting { finish(waiting.askId, .lost) }
    }

    /// Starts listening for `askId` before sending, so an answer that beats `send` returning is kept.
    private func exchange(_ message: Message, askId: UUID, within budget: Duration) async -> Outcome {
        if let waiting { finish(waiting.askId, .lost) }
        exchanges += 1
        let exchange = exchanges
        return await withCheckedContinuation { continuation in
            waiting = (askId, exchange, continuation)
            Task { @MainActor in
                do { try await send(message) } catch { finish(askId, .notSent, exchange: exchange) }
            }
            timer = Task { @MainActor in
                try? await Task.sleep(for: budget)
                guard !Task.isCancelled else { return }
                finish(askId, .timedOut, exchange: exchange)
            }
        }
    }

    /// Ends the wait for `askId`; with `exchange`, only if it's still that exchange's wait.
    @discardableResult
    private func finish(_ askId: UUID, _ outcome: Outcome, exchange: Int? = nil) -> Bool {
        guard let waiting, waiting.askId == askId, exchange == nil || exchange == waiting.exchange else { return false }
        self.waiting = nil
        timer?.cancel()
        timer = nil
        waiting.continuation.resume(returning: outcome)
        return true
    }
}
