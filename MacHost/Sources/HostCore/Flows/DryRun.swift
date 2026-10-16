import Foundation
import OnAirFlow

/// One event to replay through a flow, with a label for the result row.
public struct DryRunSample: Identifiable {
    public let id: String
    public let label: String
    public let event: FlowEvent

    public init(id: String, label: String, event: FlowEvent) {
        self.id = id; self.label = label; self.event = event
    }

    /// The same sample as if it happened at `date`.
    func moved(to date: Date) -> DryRunSample {
        var e = event
        e.date = date
        return DryRunSample(id: id, label: label, event: e)
    }

    /// The same sample with the Mac and/or watch state set, as if the host had read it. Nil leaves
    /// that field as the sample has it (unknown for a made-up or feed sample).
    func pretending(mac: MacPresence?, watch: Bool?) -> DryRunSample {
        guard mac != nil || watch != nil else { return self }
        var e = event
        if let mac { e.mac = mac }
        if let watch { e.watchConnected = watch }
        return DryRunSample(id: id, label: label, event: e)
    }

    /// A current feed item, labelled "App · Title". The label is shown on screen only.
    static func feed(_ item: RankedItem) -> DryRunSample {
        let e = item.event
        return DryRunSample(id: e.id, label: "\(e.appName ?? e.source.rawValue) · \(e.title)",
                            event: FeedFlowStage.flowEvent(for: item))
    }

    /// Past approvals record no risk level, so an approval flow is tried against one made-up
    /// request per risk level (optionally from `app`).
    public static func approvalWhatIfs(app: String?, catalog: Catalog) -> [DryRunSample] {
        let levels = catalog["cond.risk"]?.params.first?.choices ?? []
        return levels.map { level in
            DryRunSample(id: "risk:\(level)", label: "\(level.capitalized) risk" + (app.map { " · \($0)" } ?? ""),
                         event: FlowEvent(scope: .approval, source: "macApp", app: app, risk: level))
        }
    }
}

public struct DryRunRow: Identifiable, Equatable {
    public let id: String
    public let label: String
    /// The flow decided something for this event.
    public let matched: Bool
    public let trace: [TraceStep]
    /// What the flow would do, in words. Nothing is done.
    public let actions: [String]
    /// The name of the state the item would move into, when the flow ends in one.
    public let movesTo: String?
    /// What a state behavior would do, in words; nothing is done.
    public let note: String?
    /// The blocks the run passed through, for highlighting on the canvas.
    public let visited: Set<UUID>
}

public struct DryRunResult: Equatable {
    public let rows: [DryRunRow]
    /// Why nothing ran, when nothing did.
    public let problem: String?
    public let matchedCount: Int
}

/// A Mac state to try in a dry run. Not part of the rule.
public enum PretendMac: String, CaseIterable, Sendable {
    case locked, idle, active

    /// `.idle` is 120 minutes, which is idle for any "Mac idle N min" setting (1…120).
    public var presence: MacPresence {
        switch self {
        case .locked: .locked
        case .idle: .active(idleSeconds: 7_200)
        case .active: .active(idleSeconds: 0)
        }
    }
}

public enum DryRun {
    /// Replays `samples` through `flow` with the real engine and no stored state. Performs no
    /// action and reads nothing from disk.
    public static func run(_ flow: Flow, samples: [DryRunSample], catalog: Catalog = .v1,
                           pretendNow: Date? = nil, pretendMac: PretendMac? = nil,
                           pretendWatch: Bool? = nil) -> DryRunResult {
        let report = FlowValidator.validate(flow, catalog: catalog)
        guard report.isValid else {
            // Only point at the canvas when a block is actually highlighted there.
            let problem = report.issues.contains { $0.node != nil }
                ? "Fix the highlighted blocks first"
                : report.issues.first?.message ?? "Fix the rule first"
            return DryRunResult(rows: [], problem: problem, matchedCount: 0)
        }
        guard !samples.isEmpty else {
            return DryRunResult(rows: [], problem: "Nothing to try yet: no recent notifications", matchedCount: 0)
        }
        let engine = Engine(catalog: catalog)
        let rows = samples.map { original -> DryRunRow in
            let sample = (pretendNow.map(original.moved(to:)) ?? original)
                .pretending(mac: pretendMac?.presence, watch: pretendWatch)
            let outcome = engine.run(flow, event: sample.event, state: nil)
            return DryRunRow(id: sample.id, label: sample.label, matched: outcome.matched, trace: outcome.trace,
                             actions: outcome.actions.map { Inspector.describe($0, catalog: catalog) },
                             movesTo: outcome.newState.flatMap { flow.node($0)?.string("name") },
                             note: outcome.newState.flatMap { flow.node($0) }.flatMap(BehaviorText.note(for:)),
                             visited: Set(outcome.trace.map(\.node)))
        }
        return DryRunResult(rows: rows, problem: nil, matchedCount: rows.filter(\.matched).count)
    }
}
