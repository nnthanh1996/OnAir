import Foundation
import FoundationModels
import OnAirKit

/// Turns a spoken request into a validated `Plan` with Apple's on-device model.
///
/// Guided generation constrains the output to the schema below, and `action` to the
/// allowlisted IDs, so a small model can't produce free-form commands. The result still
/// goes through `ProposalValidator`, the one trust boundary for every backend.
public struct FoundationModelsBackend: Sendable {
    public init() {}

    public enum Unavailable: LocalizedError {
        case notEligible, notEnabled, notReady

        public var errorDescription: String? {
            switch self {
            case .notEligible: "This Mac can't run Apple Intelligence"
            case .notEnabled: "Turn on Apple Intelligence in System Settings to use voice requests"
            case .notReady: "Apple Intelligence is still downloading; try again later"
            }
        }
    }

    public func propose(_ request: String, shortcuts: [String]) async throws -> Plan {
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(.deviceNotEligible): throw Unavailable.notEligible
        case .unavailable(.appleIntelligenceNotEnabled): throw Unavailable.notEnabled
        case .unavailable: throw Unavailable.notReady
        }
        let session = LanguageModelSession(instructions: AgentPrompt.instructions(shortcuts: shortcuts))
        let proposal = try await session.respond(to: request, generating: GeneratedProposal.self).content
        return try proposal.raw.plan(for: request)
    }
}

/// Fields are generated in declaration order: restate, count, then steps, so the count
/// is decided before any step is written. Mirrors `RawProposal`.
@Generable
struct GeneratedProposal {
    @Guide(description: "Restate only what the user literally asked for, in a few words")
    var request: String

    @Guide(description: "How many of the available actions the user explicitly asked for; 0 if none fits", .range(0...3))
    var requestedActionCount: Int

    @Guide(description: "Exactly requestedActionCount actions, in order", .maximumCount(3))
    var steps: [GeneratedStep]

    @Guide(description: "One short sentence describing exactly those steps, or why nothing can be done")
    var summary: String

    @Guide(description: "low for media or opening apps, medium for shortcuts, high if data could be changed or deleted")
    var risk: GeneratedRisk
}

@Generable
struct GeneratedStep {
    @Guide(description: "The action to take", .anyOf(ActionID.allCases.map(\.rawValue)))
    var action: String

    @Guide(description: "App name for openApp, exact shortcut name for runShortcut, words from the item's title for markImportant and markNotImportant, theme name for setTheme, the option the user said for answerPrompt, empty otherwise")
    var argument: String
}

@Generable
enum GeneratedRisk {
    case low, medium, high

    var risk: Risk {
        switch self {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

extension GeneratedProposal {
    var raw: RawProposal {
        RawProposal(
            request: request, requestedActionCount: requestedActionCount,
            steps: steps.map { .init(action: $0.action, argument: $0.argument) },
            summary: summary, risk: risk.risk
        )
    }
}
