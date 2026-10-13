import Foundation
import Observation
import OnAirKit

/// Holds every prompt waiting for an answer, whoever asked it (CLI, agent, OpenClaw)
/// and whoever answers it (debug UI now, the watch later).
///
/// Main-actor isolated: all mutations are serialized, and the UI observes `pending` directly.
@MainActor @Observable
public final class PromptHub {
    public enum Outcome: Equatable, Sendable {
        case answered(Option)
        case expired
        case cancelled
    }

    public enum AnswerError: Error, Equatable {
        case unknownPrompt
        case invalidOption
        case expired
    }

    /// Prompts still waiting, oldest first. Transports resend these on `sync`.
    public private(set) var pending: [Prompt] = []

    public enum Event: Equatable, Sendable {
        case posted(Prompt)
        case closed(UUID, CloseReason)
        /// A still-pending prompt shown again (remind later, escalate).
        case realert(Prompt)
    }

    /// Lets the user's approval flows answer a prompt before anyone is asked. Returns the option
    /// to answer with, or nil to post the prompt as usual. An option that is not one of the
    /// prompt's own is ignored.
    @ObservationIgnored public var interceptor: (@MainActor (Prompt) -> Option?)?

    /// Called with the user's own answer (watch, menu bar, Siri), before the prompt closes. Never
    /// called for an answer an interceptor (a rule) gave, so auto-answers are never remembered.
    @ObservationIgnored public var onUserAnswer: (@MainActor (Prompt, Option) -> Void)?

    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Outcome, Never>] = [:]
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<Event>.Continuation] = [:]

    public init() {}

    /// Live stream of posted/closed prompts, for transports that push to devices.
    public func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { _ in Task { @MainActor [weak self] in self?.subscribers[id] = nil } }
        return stream
    }

    private func emit(_ event: Event) {
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    /// Publishes `prompt` and suspends until it is answered, expires or is cancelled.
    public func post(_ prompt: Prompt) async -> Outcome {
        if let option = interceptor?(prompt), prompt.options.contains(option) {
            return .answered(option)
        }
        return await withCheckedContinuation { continuation in
            waiters[prompt.id] = continuation
            pending.append(prompt)
            emit(.posted(prompt))
            let id = prompt.id
            let delay = max(0, prompt.expiresAt.timeIntervalSinceNow)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.resolve(id, .expired)
            }
        }
    }

    /// Re-delivers a pending prompt to the devices. Unknown or expired prompts are ignored.
    public func realert(_ id: UUID) {
        guard let prompt = pending.first(where: { $0.id == id }), Date.now < prompt.expiresAt else { return }
        emit(.realert(prompt))
    }

    /// Withdraws a prompt, e.g. because the requester disconnected.
    public func cancel(_ id: UUID) {
        resolve(id, .cancelled)
    }

    /// Answers a pending prompt on behalf of the user.
    ///
    /// Invariants:
    /// - First valid answer wins; any later answer for the same id fails with `.unknownPrompt`.
    /// - An answer at or after `expiresAt` must not count, even if the expiry timer hasn't fired yet.
    /// - An `optionId` that isn't one of the prompt's options is rejected and leaves the prompt pending.
    public func answer(promptId: UUID, optionId: String, now: Date = .now) throws(AnswerError) -> Option {
        guard let prompt = pending.first(where: { $0.id == promptId }) else { throw .unknownPrompt }
        guard now < prompt.expiresAt else {
            resolve(promptId, .expired) // the timer may not have fired yet; the waiter still needs an outcome
            throw .expired
        }
        guard let option = prompt.options.first(where: { $0.id == optionId }) else { throw .invalidOption }
        onUserAnswer?(prompt, option)
        resolve(promptId, .answered(option))
        return option
    }

    /// The only place a waiter is resumed. Removing it before resuming makes any
    /// second resolve for the same id a no-op, so each prompt gets exactly one outcome.
    @discardableResult
    func resolve(_ id: UUID, _ outcome: Outcome) -> Bool {
        guard let waiter = waiters.removeValue(forKey: id) else { return false }
        pending.removeAll { $0.id == id }
        waiter.resume(returning: outcome)
        switch outcome {
        case .answered: emit(.closed(id, .answered))
        case .expired: emit(.closed(id, .expired))
        case .cancelled: emit(.closed(id, .cancelled))
        }
        return true
    }
}
