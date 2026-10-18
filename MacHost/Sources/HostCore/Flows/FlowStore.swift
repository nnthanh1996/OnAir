import Foundation
import Observation
import OnAirFlow
import os

/// The user's flows, kept in `flows.json` (owner-only, written through `PrivateFile`).
///
/// Only `enable` can make a flow enabled, and only after the validator passes and, for flows with
/// risky nodes, an explicit confirmation. `save` always stores a draft, so editing an enabled
/// flow switches it off until it is enabled again.
@MainActor @Observable
public final class FlowStore {
    public static let supportedVersion = 1

    public enum EnableError: Error, Equatable {
        case unknown
        case invalid([FlowIssue])
        /// The flow can act without asking; the caller must confirm and retry.
        case needsConfirmation(risky: [UUID])
    }

    public private(set) var flows: [Flow] = []
    /// Why the file could not be read, for the menu bar problem list.
    public private(set) var loadProblem: String?

    /// Called for every flow whose stored value changed: edited, disabled, re-prioritised or removed.
    @ObservationIgnored public var onChange: ((UUID) -> Void)?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private var saveBlocked = false
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    private struct FileShape: Codable {
        var schemaVersion: Int
        var flows: [Flow]
    }
    private struct VersionOnly: Decodable { var schemaVersion: Int }

    public init(url: URL, catalog: Catalog = .v1) {
        self.url = url
        self.catalog = catalog
        load()
    }

    /// Enabled flows of `scope`, first to run first (priority, then name).
    public func enabled(_ scope: Flow.Scope) -> [Flow] {
        flows.filter { $0.status == .enabled && $0.scope == scope }
            .sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }
    }

    /// Inserts or replaces `flow` as a draft.
    public func save(_ flow: Flow) throws {
        var draft = flow
        draft.status = .draft
        var next = flows
        if let i = next.firstIndex(where: { $0.id == flow.id }) { next[i] = draft } else { next.append(draft) }
        try persist(next)
    }

    public func delete(_ id: UUID) throws {
        try persist(flows.filter { $0.id != id })
    }

    public func enable(_ id: UUID, confirmingRisk: Bool) throws {
        guard let i = flows.firstIndex(where: { $0.id == id }) else { throw EnableError.unknown }
        let report = FlowValidator.validate(flows[i], catalog: catalog)
        guard report.isValid else { throw EnableError.invalid(report.issues) }
        if !report.riskyNodes.isEmpty, !confirmingRisk { throw EnableError.needsConfirmation(risky: report.riskyNodes) }
        var next = flows
        next[i].status = .enabled
        try persist(next)
    }

    public func disable(_ id: UUID) throws {
        guard let i = flows.firstIndex(where: { $0.id == id }) else { throw EnableError.unknown }
        var next = flows
        next[i].status = .draft
        try persist(next)
    }

    /// Numbers the flows `0…n-1` in the order given: the first runs first. Unknown ids are skipped,
    /// other flows and every status stay as they are. One write.
    public func setPriorities(_ ids: [UUID]) throws {
        var next = flows
        for (priority, id) in ids.enumerated() {
            if let i = next.firstIndex(where: { $0.id == id }) { next[i].priority = priority }
        }
        try persist(next)
    }

    private func persist(_ next: [Flow]) throws {
        guard !saveBlocked else { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(FileShape(schemaVersion: Self.supportedVersion, flows: next))
        try PrivateFile.write(data, to: url)
        let old = flows
        flows = next
        let new = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for flow in old where new[flow.id] != flow { onChange?(flow.id) }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url) else {
            saveBlocked = true
            loadProblem = "Rules can't be read; changes won't be saved until the file is fixed"
            Self.log.error("flows.json could not be read; saving disabled")
            return
        }
        if let header = try? JSONDecoder().decode(VersionOnly.self, from: data), header.schemaVersion > Self.supportedVersion {
            setAside(".unsupported", problem: "Rules were saved by a newer OnAir and were set aside")
            return
        }
        // Any decode failure (bad JSON, unknown scope or status, ...) counts as corrupt.
        guard let file = try? JSONDecoder().decode(FileShape.self, from: data) else {
            setAside(".corrupt", problem: "Rules could not be read and were set aside")
            return
        }
        flows = file.flows
        Self.log.info("loaded \(file.flows.count) flows")
    }

    private func setAside(_ suffix: String, problem: String) {
        if PrivateFile.quarantine(url, suffix: suffix) {
            loadProblem = problem
            Self.log.error("flows.json set aside (\(suffix, privacy: .public))")
        } else {
            saveBlocked = true
            loadProblem = problem + "; saving is off until the file is fixed"
            Self.log.error("flows.json unreadable and could not be moved aside; saving disabled")
        }
    }
}
