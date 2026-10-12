import Foundation
import Observation
import OnAirFlow

/// Why a generator cannot run right now, in words for the person.
public struct FlowGeneratorUnavailable: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// Turns one sentence into a rule. Implementations get the sentence and the catalog and nothing
/// else: no notification, sender or approval content can reach them.
public protocol FlowGenerator: Sendable {
    /// Nil when the generator can run; otherwise why not.
    var unavailableReason: String? { get }
    func generate(prompt: String, catalog: Catalog) async throws -> Flow
}

/// The state behind "Create with AI". It is the trust boundary for generated rules: whatever a
/// generator returns is checked again, given a new id, saved as a draft and never enabled here.
@MainActor @Observable
public final class FlowAuthoringModel {
    public struct Review: Equatable {
        public let flow: Flow
        /// One line per block, e.g. "App is · App: Slack".
        public let blocks: [String]
        /// Blocks that act without asking; empty for a harmless rule.
        public let warnings: [String]
    }

    public enum Phase: Equatable {
        case idle
        case generating
        case failed(String)
        case review(Review)
    }

    public var prompt = ""
    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let generator: any FlowGenerator
    @ObservationIgnored private let catalog: Catalog
    /// Bumped by reset() and each generate(); a run whose number is stale must not save or touch phase.
    @ObservationIgnored private var generation = 0

    public init(store: FlowStore, generator: any FlowGenerator, catalog: Catalog = .v1) {
        self.store = store
        self.generator = generator
        self.catalog = catalog
    }

    public var unavailableReason: String? { generator.unavailableReason }

    public var canGenerate: Bool {
        unavailableReason == nil && phase != .generating && FlowPrompt.cleaned(prompt) != nil
    }

    /// Runs the generator. Cancelling the calling task leaves nothing saved.
    public func generate() async {
        guard canGenerate, let request = FlowPrompt.cleaned(prompt) else { return }
        generation += 1
        let mine = generation
        phase = .generating
        do {
            let flow = try await generator.generate(prompt: request, catalog: catalog)
            guard mine == generation else { return }
            try Task.checkCancellation()
            phase = accept(flow)
        } catch {
            guard mine == generation else { return }
            phase = Task.isCancelled ? .idle : .failed(Self.message(for: error))
        }
    }

    /// Back to an empty prompt, for closing the sheet.
    public func reset() {
        generation += 1
        phase = .idle
        prompt = ""
    }

    // MARK: private

    private func accept(_ generated: Flow) -> Phase {
        var flow = generated
        // The store keys rules by id, so a generator must not be able to name an existing one.
        flow.id = UUID()
        flow.status = .draft
        flow.priority = (store.enabled(flow.scope).map(\.priority).max() ?? -1) + 1
        let report = FlowValidator.validate(flow, catalog: catalog)
        guard report.isValid else {
            return .failed(Self.message(for: AuthoringFailure.invalid(report.issues.map(\.message))))
        }
        do { try store.save(flow) } catch { return .failed("Couldn't save the rule") }
        let blocks = flow.nodes.compactMap { node -> String? in
            guard let kind = catalog[node.kind] else { return nil }
            let detail = Inspector.summary(for: node, kind: kind)
            return detail.isEmpty ? kind.title : "\(kind.title) · \(detail)"
        }
        let warnings = report.riskyNodes.compactMap { flow.node($0) }.compactMap { catalog[$0.kind] }
            .map { "\($0.title) — acts without asking you" }
        return .review(Review(flow: flow, blocks: blocks, warnings: warnings))
    }

    /// Only our own messages are shown. Other errors (the model's, the system's) may carry the
    /// user's words, so they get a generic line and are not logged.
    private static func message(for error: Error) -> String {
        if let failure = error as? AuthoringFailure { return failure.errorDescription ?? fallback }
        if let unavailable = error as? FlowGeneratorUnavailable { return unavailable.reason }
        return fallback
    }

    private static let fallback = "Couldn't make a rule from that. Try saying it differently."
}
