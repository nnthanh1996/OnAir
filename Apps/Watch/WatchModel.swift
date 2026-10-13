import Foundation
import Observation
import OnAirKit
import WatchKit

@MainActor @Observable
final class WatchModel {
    typealias Status = MacSession.Status

    @ObservationIgnored let session: MacSession
    /// One spoken request at a time, for Siri's "Ask OnAir".
    @ObservationIgnored let voice: VoiceTurn
    /// The link to the Mac, shared with the iPhone's implementation.
    var status: Status { session.status }
    /// Pending decisions, oldest first.
    private(set) var prompts: [Prompt] = [] {
        didSet {
            guard prompts != oldValue else { return }
            snapshotChanged()
            // A failed choice is moot once its question is gone (answered elsewhere, expired).
            if let failed = failedChoice, !prompts.contains(where: { $0.id == failed.prompt.id }) { failedChoice = nil }
        }
    }
    /// Short feedback line: result of the last choice, or the last error.
    private(set) var banner: String?
    /// Whether an agent on the Mac is busy (`activity` messages). Only meaningful while connected.
    private(set) var agentWorking = false
    /// True from sending a voice request until the Mac reports how it went.
    private(set) var thinking = false
    /// The Mac app we last heard from (a question or agent activity), for its icon.
    private(set) var lastApp: SourceApp?
    /// The option just sent, shown for a moment as confirmation.
    private(set) var justSent: String?
    /// A choice that couldn't be sent; the "Not sent" screen offers to try it again.
    private(set) var failedChoice: FailedChoice?

    struct FailedChoice: Equatable {
        let option: Option
        let prompt: Prompt
    }

    /// What the screen expresses, derived from the connection and what's happening on the Mac.
    var mood: Mood {
        guard case .connected = status else { return .dormant }
        if justSent != nil { return .chosen }
        return (agentWorking || thinking) ? .working : .idle
    }

    private var mac: PairedMac? { session.mac }
    /// Told whenever the snapshot for the iPhone app changes (pairing, connection, questions).
    @ObservationIgnored var onSnapshotChange: ((WatchSnapshot) -> Void)?
    /// Prompts we already buzzed for, so a resend after reconnecting stays silent.
    @ObservationIgnored private var notified: Set<UUID> = []
    @ObservationIgnored private var choseReset: Task<Void, Never>?
    /// The label of a choice just sent; the Mac's `result` echoing it is not news.
    @ObservationIgnored private var pendingChoiceEcho: String?
    @ObservationIgnored private var lastNotice: String?
    @ObservationIgnored private var bannerReset: Task<Void, Never>?
    /// APNs token, so the Mac can wake us when a decision arrives while we're suspended.
    @ObservationIgnored private var pushToken: Data?
    /// A prompt Siri said to approve that hasn't arrived yet; it goes first when it does.
    @ObservationIgnored private var frontPrompt: UUID?

    /// This watch's state for the iPhone app.
    var snapshot: WatchSnapshot {
        let pairedMac = mac.map { mac in
            WatchSnapshot.PairedMac(name: mac.displayName, fingerprint: mac.fingerprint ?? "?")
        }
        let connection: WatchSnapshot.Connection = switch status {
        case .unpaired: .unpaired
        case .pairing: .pairing
        case .connecting: .connecting
        case .connected(let kind): .connected(kind)
        case .offline(let reason): .offline(reason)
        }
        return WatchSnapshot(mac: pairedMac, connection: connection, pending: prompts.map(WatchSnapshot.PendingQuestion.init))
    }

    private func snapshotChanged() {
        onSnapshotChange?(snapshot)
    }

    init() {
        let session = MacSession(role: .watch, deviceName: { WKInterfaceDevice.current().name })
        self.session = session
        voice = VoiceTurn(session: session)
        session.onStatusChange = { [weak self] in self?.sessionChanged() }
        session.onSessionStart = { [weak self] in
            // The Mac is the source of truth: drop what we had (some may have closed while we
            // were away) and rebuild from its resend of everything still pending.
            self?.prompts.removeAll()
            self?.agentWorking = false // the Mac's reply to sync says whether it still is
            // A request sent on an earlier connection can't report back on this one.
            self?.thinking = false
        }
        session.onConnected = { [weak self] send in
            if let token = self?.pushToken { try? await send(.pushToken(token)) }
        }
        session.onMessage = { [weak self] message in self?.handle(message) }
        session.onForgotten = { [weak self] in self?.prompts.removeAll() }
    }

    /// The session's status or notice changed: refresh the iPhone's snapshot and mirror the notice.
    private func sessionChanged() {
        if !session.isConnected { voice.connectionLost() } // Siri hears "lost" now, not after the wait
        if session.notice != lastNotice {
            lastNotice = session.notice
            banner = session.notice
        }
        snapshotChanged()
    }

    /// Called when watchOS hands us a (possibly new) APNs token. Sent now if connected,
    /// otherwise with the next connection.
    func setPushToken(_ token: Data) {
        guard token != pushToken else { return }
        pushToken = token
        Task { try? await session.send(.pushToken(token)) }
    }

    // MARK: Pairing

    /// Registers this watch with the Mac described by a `onair://pair` link.
    /// The Mac then asks its user to approve, so this can take up to a minute.
    func pair(with url: URL) async { await session.pair(with: url, apnsToken: pushToken) }

    func connect() { session.connect() }
    func reconnect() { session.reconnect() }
    func disconnect() { session.disconnect() }
    func unpair(fingerprint: String) async { await session.unpair(fingerprint: fingerprint) }

    // MARK: Messages

    private func handle(_ message: Message) {
        switch message {
        case .prompt(let prompt):
            guard prompt.expiresAt > .now else { return }
            if let app = prompt.app { lastApp = app }
            // A reminder from the Mac (remind later, escalate) raises `repeatNo`: alert again even
            // though this prompt is already shown. A plain resend on sync keeps it the same.
            let known = prompts.first(where: { $0.id == prompt.id })
            let realerted = (prompt.repeatNo ?? 0) > (known?.repeatNo ?? 0)
            if let index = prompts.firstIndex(where: { $0.id == prompt.id }) {
                prompts[index] = prompt
            } else if prompt.id == frontPrompt {
                prompts.insert(prompt, at: 0)
                frontPrompt = nil
            } else {
                prompts.append(prompt)
            }
            if notified.insert(prompt.id).inserted || realerted {
                WKInterfaceDevice.current().play(.notification)
            }
        case .promptClosed(let id, _):
            prompts.removeAll { $0.id == id }
            notified.remove(id)
        case .activity(let working, let app):
            agentWorking = working
            if let app { lastApp = app }
        case .thinking:
            thinking = true
        case .result(_, let message):
            // The reply to our own choice just repeats its label; it neither ends a voice
            // request nor needs showing (the Sent screen already did).
            if let echo = pendingChoiceEcho, echo == message {
                pendingChoiceEcho = nil
                break
            }
            thinking = false
            show(message)
        case .error(_, let message):
            thinking = false
            show(message)
        case .answer(let askId, let reply):
            thinking = false
            // Siri gave up waiting (or the request came from elsewhere): show it instead.
            if !voice.deliver(askId: askId, reply: reply) { show(reply.speech) }
        default:
            break
        }
    }

    /// Siri said "Approve it on your watch": that question goes first. It may still be on its
    /// way from the Mac, so remember it until it arrives.
    func bringToFront(_ promptId: UUID?) {
        guard let promptId else { return }
        if let index = prompts.firstIndex(where: { $0.id == promptId }) {
            prompts.insert(prompts.remove(at: index), at: 0)
        } else {
            frontPrompt = promptId
        }
    }

    /// Shows a result (e.g. a voice request's outcome) under the status for a few seconds.
    private func show(_ message: String) {
        banner = message
        bannerReset?.cancel()
        bannerReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, self?.banner == message else { return }
            self?.banner = nil
        }
    }

    /// Sends the user's choice. The prompt disappears when the Mac confirms with `promptClosed`.
    func choose(_ option: Option, for prompt: Prompt) async {
        do {
            pendingChoiceEcho = option.label // before sending: the reply can beat the send's completion
            try await session.send(.choose(promptId: prompt.id, optionId: option.id))
            WKInterfaceDevice.current().play(.click)
            justSent = option.label
            choseReset?.cancel()
            choseReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.justSent = nil
            }
        } catch {
            pendingChoiceEcho = nil
            failedChoice = FailedChoice(option: option, prompt: prompt)
            WKInterfaceDevice.current().play(.failure)
        }
    }

    /// Sends the failed choice again; if it fails again, the "Not sent" screen comes back.
    func retryFailedChoice() async {
        guard let failed = failedChoice else { return }
        failedChoice = nil
        await choose(failed.option, for: failed.prompt)
    }

    /// Back to the question, which is still waiting.
    func dismissFailedChoice() {
        failedChoice = nil
    }

    /// Drops prompts whose deadline passed while no `promptClosed` arrived (e.g. offline).
    /// Called every second: mutating `prompts` even with nothing to drop redraws every screen that reads it.
    func pruneExpired(now: Date = .now) {
        guard prompts.contains(where: { $0.expiresAt <= now }) else { return }
        prompts.removeAll { $0.expiresAt <= now }
    }
}
