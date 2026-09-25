import Foundation
import Observation

/// The model that turns voice requests into plans.
public enum AgentBackend: Sendable {
    case appleIntelligence
    case local(LocalLLMBackend)

    public func propose(_ request: String, shortcuts: [String]) async throws -> Plan {
        switch self {
        case .appleIntelligence: try await FoundationModelsBackend().propose(request, shortcuts: shortcuts)
        case .local(let backend): try await backend.propose(request, shortcuts: shortcuts)
        }
    }
}

/// What handles a voice request: a model that proposes a plan for the watch to approve, or
/// OpenClaw's own agent (whose commands reach the watch through the approvals bridge).
public enum Brain: Sendable {
    case planner(AgentBackend)
    case openClaw
}

/// Which brain to use, chosen in the menu bar and kept in UserDefaults.
/// Apple Intelligence is the default; a local OpenAI-compatible server and OpenClaw are alternatives.
@MainActor @Observable
public final class AgentSettings {
    public enum Kind: String, CaseIterable, Sendable {
        case appleIntelligence
        case local
        case openClaw
    }

    public var kind: Kind { didSet { defaults.set(kind.rawValue, forKey: "agent.kind") } }
    /// Ollama's default; LM Studio's is http://127.0.0.1:1234.
    public var baseURL: String { didSet { defaults.set(baseURL, forKey: "agent.baseURL") } }
    /// As the server names it, e.g. "qwen3:4b" (Ollama) or "glm-4-9b-0414" (LM Studio).
    public var model: String { didSet { defaults.set(model, forKey: "agent.model") } }
    /// Requests contain what the user said; sending them off this Mac must be a deliberate choice.
    public var allowNonLocalServer: Bool { didSet { defaults.set(allowNonLocalServer, forKey: "agent.allowNonLocal") } }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        kind = defaults.string(forKey: "agent.kind").flatMap(Kind.init(rawValue:)) ?? .appleIntelligence
        baseURL = defaults.string(forKey: "agent.baseURL") ?? "http://127.0.0.1:11434"
        model = defaults.string(forKey: "agent.model") ?? ""
        allowNonLocalServer = defaults.bool(forKey: "agent.allowNonLocal")
    }

    public enum Problem: LocalizedError, Equatable {
        case invalidURL
        case notLocal(String)
        case noModel

        public var errorDescription: String? {
            switch self {
            case .invalidURL: "The model server address isn't a valid http(s) URL"
            case .notLocal(let host): "\(host) isn't on this Mac. Allow non-local servers to send requests there."
            case .noModel: "Enter the local model's name (as your model server lists it)"
            }
        }
    }

    /// The configured brain, or why it can't be used.
    public func brain(transport: LocalLLMBackend.Transport? = nil) throws(Problem) -> Brain {
        switch kind {
        case .appleIntelligence:
            return .planner(.appleIntelligence)
        case .openClaw:
            return .openClaw
        case .local:
            guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces)),
                  ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(), !host.isEmpty
            else { throw .invalidURL }
            guard allowNonLocalServer || Self.isLoopback(host) else { throw .notLocal(host) }
            let model = model.trimmingCharacters(in: .whitespaces)
            guard !model.isEmpty else { throw .noModel }
            return .planner(.local(transport.map { LocalLLMBackend(baseURL: url, model: model, transport: $0) }
                ?? LocalLLMBackend(baseURL: url, model: model)))
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }
}
