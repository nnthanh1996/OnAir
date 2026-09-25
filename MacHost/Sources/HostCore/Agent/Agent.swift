import Foundation
import WatchClawKit

/// Handles a voice request end to end: model proposes → user approves on the watch → the
/// Mac runs it. The model never executes anything; only an approved, validated plan runs.
@MainActor
public final class Agent {
    public typealias Propose = @Sendable (_ request: String, _ shortcuts: [String]) async throws -> Plan
    public typealias Run = @MainActor (_ steps: [ActionStep]) async -> (ok: Bool, message: String)

    private let hub: PromptHub
    private let propose: Propose
    private let execute: Run
    private let shortcuts: @Sendable () async -> [String]

    public init(
        hub: PromptHub,
        propose: @escaping Propose = { try await FoundationModelsBackend().propose($0, shortcuts: $1) },
        execute: @escaping Run = { await ActionRunner().run($0) },
        shortcuts: @escaping @Sendable () async -> [String] = { (try? await ActionRunner.shortcutNames()) ?? [] }
    ) {
        self.hub = hub
        self.propose = propose
        self.execute = execute
        self.shortcuts = shortcuts
    }

    /// Option ids on the approval prompt.
    static let approve = Option(id: "approve", label: "Approve")
    static let deny = Option(id: "deny", label: "Deny")

    /// Returns what to tell the watch afterwards.
    public func handle(_ request: String) async -> (ok: Bool, message: String) {
        let plan: Plan
        do {
            plan = try await propose(request, await shortcuts())
        } catch {
            return (false, error.localizedDescription)
        }
        guard !plan.steps.isEmpty else { return (false, plan.summary) }

        // The title is built from the validated steps, not the model's wording, so what the user
        // approves is exactly what will run even if the model's summary drifts.
        let prompt = Prompt(
            source: "agent", title: plan.steps.map(\.summary).joined(separator: " · "),
            body: plan.summary,
            options: [Self.approve, Self.deny], risk: plan.risk, expiresAt: .now + 60
        )
        switch await hub.post(prompt) {
        case .answered(let option) where option.id == Self.approve.id:
            return await execute(plan.steps)
        case .answered:
            return (true, "Denied. Nothing was done.")
        case .expired:
            return (false, "Not approved in time. Nothing was done.")
        case .cancelled:
            return (false, "Cancelled. Nothing was done.")
        }
    }
}
