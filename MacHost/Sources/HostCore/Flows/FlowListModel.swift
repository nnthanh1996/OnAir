import Foundation
import Observation
import OnAirFlow

/// What the Rules list shows and the actions it offers. The store stays the only writer.
@MainActor @Observable
public final class FlowListModel {
    public struct Row: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        public let scope: Flow.Scope
        public let status: Flow.Status
        /// The actions the rule can take, e.g. "Mute, Pin".
        public let summary: String
        public let hasRiskyBlocks: Bool
        /// Why the rule cannot be enabled yet, in plain words.
        public let problems: [String]
    }

    /// What the enable sheet shows before a rule that can act on its own is switched on.
    public struct RiskSummary: Equatable {
        public let flowName: String
        public let lines: [String]
    }

    public enum EnableResult: Equatable {
        case enabled
        case needsConfirmation(RiskSummary)
        case invalid([String])
        case failed(String)
    }

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let catalog: Catalog

    public init(store: FlowStore, catalog: Catalog = .v1) {
        self.store = store
        self.catalog = catalog
    }

    public var isEmpty: Bool { store.flows.isEmpty }
    public var loadProblem: String? { store.loadProblem }

    public func enabled(_ scope: Flow.Scope) -> [Row] { store.enabled(scope).map(row) }

    public var drafts: [Row] {
        store.flows.filter { $0.status == .draft }.sorted { $0.name < $1.name }.map(row)
    }

    // MARK: actions

    /// Enables `id`. A rule with blocks that act without asking comes back as `needsConfirmation`
    /// until the caller passes `confirmingRisk: true`, which only the confirm button does.
    public func enable(_ id: UUID, confirmingRisk: Bool) -> EnableResult {
        do {
            try store.enable(id, confirmingRisk: confirmingRisk)
            return .enabled
        } catch FlowStore.EnableError.invalid(let issues) {
            return .invalid(issues.map(\.message))
        } catch FlowStore.EnableError.needsConfirmation(let risky) {
            guard let flow = store.flows.first(where: { $0.id == id }) else { return .failed(Self.gone) }
            let lines = risky.compactMap { flow.node($0) }.compactMap { catalog[$0.kind] }
                .map { "\($0.title) — acts without asking you" }
            return .needsConfirmation(RiskSummary(flowName: flow.name, lines: lines))
        } catch FlowStore.EnableError.unknown {
            return .failed(Self.gone)
        } catch {
            return .failed("Couldn't save the rule")
        }
    }

    /// Returns an error message, or nil on success.
    public func disable(_ id: UUID) -> String? { attempt { try store.disable(id) } }

    public func delete(_ id: UUID) -> String? {
        guard store.flows.contains(where: { $0.id == id }) else { return Self.gone }
        return attempt { try store.delete(id) }
    }

    /// A new draft with only its starting block, ordered after the scope's enabled rules.
    /// Not saved: it exists only in the editor until the user saves it.
    public func makeNew(scope: Flow.Scope) -> Flow {
        var flow = FlowDraft.blank(scope: scope, name: "New rule", catalog: catalog).flow
        flow.priority = (store.enabled(scope).map(\.priority).max() ?? -1) + 1
        return flow
    }

    // MARK: order

    public func canMove(_ id: UUID, up: Bool) -> Bool { neighbour(of: id, up: up) != nil }

    /// Swaps `id` with the enabled rule above or below it in its scope. Returns an error message,
    /// or nil on success and when there is nothing to swap with.
    public func move(_ id: UUID, up: Bool) -> String? {
        guard let flow = store.flows.first(where: { $0.id == id }), let other = neighbour(of: id, up: up) else { return nil }
        var ids = store.enabled(flow.scope).map(\.id)
        guard let i = ids.firstIndex(of: id), let j = ids.firstIndex(of: other) else { return nil }
        ids.swapAt(i, j)
        // setPriorities numbers exactly the ids given 0...n-1, so pass every flow of the scope
        // (enabled in their new order, then drafts) to avoid gaps and clashes.
        let drafts = store.flows.filter { $0.scope == flow.scope && $0.status != .enabled }
            .sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }.map(\.id)
        ids += drafts
        return attempt { try store.setPriorities(ids) }
    }

    // MARK: private

    private static let gone = "That rule no longer exists"

    private func neighbour(of id: UUID, up: Bool) -> UUID? {
        guard let flow = store.flows.first(where: { $0.id == id }), flow.status == .enabled else { return nil }
        let ids = store.enabled(flow.scope).map(\.id)
        guard let i = ids.firstIndex(of: id) else { return nil }
        let j = up ? i - 1 : i + 1
        return ids.indices.contains(j) ? ids[j] : nil
    }

    private func attempt(_ work: () throws -> Void) -> String? {
        do { try work(); return nil } catch FlowStore.EnableError.unknown { return Self.gone } catch { return "Couldn't save the rule" }
    }

    private func row(_ flow: Flow) -> Row {
        let report = FlowValidator.validate(flow, catalog: catalog)
        var seen = Set<String>()
        let actions = flow.nodes.compactMap { catalog[$0.kind] }
            .filter { $0.category == .action && seen.insert($0.id).inserted }.map(\.title)
        return Row(id: flow.id, name: flow.name, scope: flow.scope, status: flow.status,
                   summary: actions.isEmpty ? "No actions yet" : actions.joined(separator: ", "),
                   hasRiskyBlocks: !report.riskyNodes.isEmpty, problems: report.issues.map(\.message))
    }
}
