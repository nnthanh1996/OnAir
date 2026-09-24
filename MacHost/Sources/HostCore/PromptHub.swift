import Foundation
import Observation
import WatchClawKit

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

    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Outcome, Never>] = [:]

    public init() {}

    /// Publishes `prompt` and suspends until it is answered, expires or is cancelled.
    public func post(_ prompt: Prompt) async -> Outcome {
        await withCheckedContinuation { continuation in
            waiters[prompt.id] = continuation
            pending.append(prompt)
            let id = prompt.id
            let delay = max(0, prompt.expiresAt.timeIntervalSinceNow)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.resolve(id, .expired)
            }
        }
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
        return true
    }
}
