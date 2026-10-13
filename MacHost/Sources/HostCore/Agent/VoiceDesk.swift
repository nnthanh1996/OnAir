import Foundation
import OnAirKit

/// Who is talking to Siri: a paired watch or iPhone (by its key), or Siri on this Mac.
public enum VoiceCaller: Equatable, Sendable {
    case watch(keyId: String)
    case phone(keyId: String)
    case local
}

/// The Mac side of a spoken request. The model only proposes; this decides what happens:
/// questions are answered from the Mac's state, controls are done (or handed back to the
/// device), Mac actions wait for "Approve?" and answers go to the waiting question. Siri never
/// confirms anything high risk: that stays on the watch.
@MainActor
public final class VoiceDesk {
    public typealias Propose = @Sendable (_ request: String, _ shortcuts: [String]) async throws -> Plan
    public typealias Execute = @MainActor (_ steps: [ActionStep]) async -> (ok: Bool, message: String)

    /// Option ids on a Mac action's approval card.
    static let approve = Option(id: "approve", label: "Approve")
    static let deny = Option(id: "deny", label: "Deny")

    /// What a Siri "Approve?" will do.
    private enum Pending {
        /// The card is already posted; `run` finishes when it's answered, from Siri or the watch.
        case macAction(promptId: UUID, run: Task<String, Never>)
        case answer(promptId: UUID, option: Option)
    }

    private struct Entry {
        let caller: VoiceCaller
        let pending: Pending
        let expiresAt: Date
    }

    private let hub: PromptHub
    private let activity: AgentActivity
    private let feedItems: @MainActor () -> [FeedItem]
    private let mark: @MainActor (_ itemId: String, _ signal: FeedSignal) -> Void
    private let propose: Propose
    private let execute: Execute
    private let shortcuts: @Sendable () async -> [String]
    private let now: () -> Date
    private var entries: [UUID: Entry] = [:]

    public init(
        hub: PromptHub, activity: AgentActivity,
        feedItems: @escaping @MainActor () -> [FeedItem],
        mark: @escaping @MainActor (_ itemId: String, _ signal: FeedSignal) -> Void,
        propose: @escaping Propose, execute: @escaping Execute,
        shortcuts: @escaping @Sendable () async -> [String],
        now: @escaping () -> Date = Date.init
    ) {
        self.hub = hub
        self.activity = activity
        self.feedItems = feedItems
        self.mark = mark
        self.propose = propose
        self.execute = execute
        self.shortcuts = shortcuts
        self.now = now
    }

    /// Plans a request and says what happens next. `id` is the device's askId; a `.confirm`
    /// reply keeps it for `confirm(askId:approve:from:)`. With a `budget`, a slow plan answers
    /// "still thinking" and keeps going: a risky or Mac action still lands as a card that waits.
    public func ask(_ request: String, id: UUID, from caller: VoiceCaller, within budget: Duration) async -> VoiceReply {
        let planning = Task { await ask(request, id: id, from: caller) }
        return await Self.first(of: planning, within: budget) ?? VoiceReply(speech: VoiceLines.stillThinking)
    }

    public func ask(_ request: String, id: UUID, from caller: VoiceCaller) async -> VoiceReply {
        let plan: Plan
        do {
            plan = try await propose(request, await shortcuts())
        } catch PlanError.mixedKinds {
            return VoiceReply(speech: VoiceSpeech.oneThing)
        } catch is PlanError {
            return VoiceReply(speech: VoiceSpeech.nothingFits)
        } catch {
            return VoiceReply(speech: (error as? LocalizedError)?.errorDescription ?? VoiceLines.unclear)
        }
        guard let kind = plan.kind, let step = plan.steps.first else { return VoiceReply(speech: VoiceSpeech.nothingFits) }
        switch kind {
        case .question: return VoiceReply(speech: answer(step.action))
        case .control: return control(step, from: caller)
        case .macAction: return startMacAction(plan, id: id, from: caller)
        case .answer: return startAnswer(step.argument ?? "", id: id, from: caller)
        }
    }

    /// Siri's "Approve?" was answered. Nil when this caller has no such ask. An approved action
    /// that outlasts `budget` keeps running, and Siri hears it's still running.
    public func confirm(askId: UUID, approve: Bool, from caller: VoiceCaller,
                        within budget: Duration = VoiceTurn.Budgets.standard.final) async -> VoiceReply? {
        let now = now()
        // Kept a minute past expiry, so a late "yes" hears "expired" rather than nothing.
        entries = entries.filter { now <= $0.value.expiresAt + 60 }
        guard let entry = entries[askId], entry.caller == caller else { return nil }
        entries[askId] = nil
        guard now < entry.expiresAt else { return VoiceReply(speech: VoiceLines.expired) }
        switch entry.pending {
        case .macAction(let promptId, let run):
            do {
                _ = try hub.answer(promptId: promptId, optionId: approve ? Self.approve.id : Self.deny.id, now: now)
            } catch {
                return VoiceReply(speech: Self.line(for: error))
            }
            let outcome = await Self.first(of: run, within: budget)
            return VoiceReply(speech: outcome ?? (approve ? VoiceLines.stillRunning : VoiceLines.cancelled))
        case .answer(let promptId, let option):
            // Declining leaves the question waiting for the watch.
            guard approve else { return VoiceReply(speech: VoiceLines.cancelled) }
            do {
                _ = try hub.answer(promptId: promptId, optionId: option.id, now: now)
                return VoiceReply(speech: VoiceSpeech.answered(option.label))
            } catch {
                return VoiceReply(speech: Self.line(for: error))
            }
        }
    }

    // MARK: Kinds

    private func answer(_ question: ActionID) -> String {
        switch question {
        case .readPending: VoiceSpeech.pending(hub.pending)
        case .readFeed: VoiceSpeech.feed(feedItems())
        default: VoiceSpeech.status(working: activity.isWorking, app: activity.app, waiting: hub.pending.count)
        }
    }

    private func control(_ step: ActionStep, from caller: VoiceCaller) -> VoiceReply {
        let words = step.argument ?? ""
        switch step.action {
        case .markImportant, .markNotImportant:
            let signal: FeedSignal = step.action == .markImportant ? .important : .notImportant
            let found = VoiceMatch.feedItems(matching: words, in: feedItems())
            switch found.count {
            case 0: return VoiceReply(speech: VoiceSpeech.notInFeed)
            case 1:
                mark(found[0].id, signal)
                return VoiceReply(speech: VoiceSpeech.marked(found[0], signal))
            default: return VoiceReply(speech: VoiceSpeech.manyItems(found.count, words))
            }
        case .setTheme:
            // Themes live on the iPhone and watch; the device matches the name and may say it has none.
            guard caller != .local else { return VoiceReply(speech: VoiceLines.doFromPhone) }
            return VoiceReply(speech: VoiceLines.switched(to: words), next: .directive(.setTheme(name: words)))
        default: // reconnectWatch
            switch caller {
            case .phone: return VoiceReply(speech: VoiceLines.reconnecting, next: .directive(.reconnectWatch))
            case .watch: return VoiceReply(speech: VoiceLines.watchAlreadyConnected)
            case .local: return VoiceReply(speech: VoiceLines.doFromPhone)
            }
        }
    }

    private func startMacAction(_ plan: Plan, id: UUID, from caller: VoiceCaller) -> VoiceReply {
        // The title is built from the validated steps, not the model's wording, so what the user
        // approves is exactly what will run.
        let prompt = Prompt(source: "agent", title: plan.steps.map(\.summary).joined(separator: " · "), body: plan.summary,
                            options: [Self.approve, Self.deny], risk: plan.risk, expiresAt: now() + 60)
        // Starts synchronously, so the card is pending before Siri asks "Approve?" and the watch can answer it too.
        let run = Task.immediate { [self] () -> String in
            switch await hub.post(prompt) {
            case .answered(let option) where option.id == Self.approve.id: await execute(plan.steps).message
            case .answered, .cancelled: VoiceLines.cancelled
            case .expired: VoiceLines.expired
            }
        }
        guard plan.risk != .high else { return approveOnWatch(prompt.id, caller) }
        entries[id] = Entry(caller: caller, pending: .macAction(promptId: prompt.id, run: run), expiresAt: prompt.expiresAt)
        return VoiceReply(speech: VoiceSpeech.confirmSteps(plan.steps), next: .confirm)
    }

    private func startAnswer(_ words: String, id: UUID, from caller: VoiceCaller) -> VoiceReply {
        // Questions are answered on the watch or the Mac, never the iPhone (same rule as `.choose`).
        if case .phone = caller { return VoiceReply(speech: VoiceSpeech.answerOnWatch) }
        // Skip the desk's own approval cards: only the asker may answer those.
        guard let prompt = hub.pending.first(where: { $0.source != "agent" }) else { return VoiceReply(speech: VoiceSpeech.nothingWaiting) }
        guard prompt.risk != .high else { return approveOnWatch(prompt.id, caller) }
        guard case .match(let option) = VoiceMatch.option(for: words, in: prompt.options) else {
            return VoiceReply(speech: VoiceMatch.optionList(prompt.options) + "?")
        }
        entries[id] = Entry(caller: caller, pending: .answer(promptId: prompt.id, option: option), expiresAt: prompt.expiresAt)
        return VoiceReply(speech: VoiceSpeech.asks(prompt, option), next: .confirm)
    }

    /// High risk: the watch opens the card itself; elsewhere Siri only says where to approve it.
    private func approveOnWatch(_ promptId: UUID, _ caller: VoiceCaller) -> VoiceReply {
        let onWatch: UUID? = if case .watch = caller { promptId } else { nil }
        return VoiceReply(speech: VoiceSpeech.risky(onMac: caller == .local), next: .approveOnWatch(promptId: onWatch))
    }

    /// `work`'s value, or nil if `budget` runs out first. `work` keeps going either way.
    private static func first<T: Sendable>(of work: Task<T, Never>, within budget: Duration) async -> T? {
        let race = Race<T?>()
        return await withCheckedContinuation { continuation in
            race.continuation = continuation
            let timer = Task { @MainActor in
                try? await Task.sleep(for: budget)
                race.finish(nil)
            }
            Task { @MainActor in
                race.finish(await work.value)
                timer.cancel()
            }
        }
    }

    private static func line(for error: PromptHub.AnswerError) -> String {
        error == .expired ? VoiceLines.expired : VoiceLines.alreadyAnswered
    }
}

/// Whichever finishes first resumes the waiting caller; the other is ignored.
@MainActor
private final class Race<T: Sendable> {
    var continuation: CheckedContinuation<T, Never>?

    func finish(_ value: T) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
