import Foundation
import FoundationModels
import OnAirFlow

/// Draws a rule from a sentence with Apple's on-device model.
///
/// Guided generation limits the output to the shape below and each block's kind to the catalog's
/// ids, so the model cannot write code or commands. `FlowSpec.build` and the validator still
/// check the result: this type is not the trust boundary.
public struct FoundationModelsFlowGenerator: FlowGenerator {
    public init() {}

    public var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            nil
        case .unavailable(.deviceNotEligible):
            "This Mac can't run Apple Intelligence, so rules can't be drawn from a sentence. You can still build one by hand."
        case .unavailable(.appleIntelligenceNotEnabled):
            "Turn on Apple Intelligence in System Settings to describe a rule in words. You can still build one by hand."
        case .unavailable:
            "Apple Intelligence is still downloading. Try again later, or build the rule by hand."
        }
    }

    public func generate(prompt: String, catalog: Catalog) async throws -> Flow {
        if let reason = unavailableReason { throw FlowGeneratorUnavailable(reason) }
        let session = LanguageModelSession(instructions: FlowPrompt.instructions(catalog: catalog))
        let rule = try await session.respond(to: prompt, generating: GeneratedRule.self).content
        return try rule.spec.build(catalog: catalog)
    }
}

/// Fields are generated in declaration order: the scope first, so the kinds that follow are
/// chosen for it. Mirrors `FlowSpec`. The kind choices are fixed to `Catalog.v1` here; a rule
/// built from another catalog is still checked against that catalog by `FlowSpec.build`.
@Generable
struct GeneratedRule {
    // The literal "start" below is FlowSpec.startKey; keep them in step.
    @Guide(description: "A short name for the rule, a few words")
    var name: String

    @Guide(description: "feed for rules about notifications, approval for rules about approval requests")
    var scope: GeneratedScope

    @Guide(description: "The blocks of the rule, not including start. Empty if nothing fits the request", .maximumCount(12))
    var blocks: [GeneratedBlock]

    @Guide(description: "Links from start or from a block's output to the next block", .maximumCount(16))
    var links: [GeneratedLink]
}

@Generable
enum GeneratedScope {
    case feed, approval
}

@Generable
struct GeneratedBlock {
    @Guide(description: "A short unique name such as a, b, c. Never start")
    var key: String

    @Guide(description: "The kind of block", .anyOf(Catalog.v1.authorableKinds.map(\.id)))
    var kind: String

    @Guide(description: "The settings this kind needs, each a name and a value written as text. Empty if none", .maximumCount(4))
    var settings: [GeneratedSetting]
}

@Generable
struct GeneratedSetting {
    @Guide(description: "The setting's name exactly as listed for the kind")
    var name: String

    @Guide(description: "The value as text: digits for numbers, words separated by commas for lists, seconds for durations")
    var value: String
}

@Generable
struct GeneratedLink {
    @Guide(description: "The key of the block the link starts at, or start")
    var from: String

    @Guide(description: "The output used: yes or no for conditions, next for others, timeout for a state's timer")
    var port: String

    @Guide(description: "The key of the block the link goes to")
    var to: String
}

extension GeneratedRule {
    var spec: FlowSpec {
        FlowSpec(
            name: name, scope: scope == .feed ? .feed : .approval,
            blocks: blocks.map { block in
                FlowSpec.Block(key: block.key, kind: block.kind,
                               settings: block.settings.map { FlowSpec.Setting(name: $0.name, value: $0.value) })
            },
            links: links.map { FlowSpec.Link(from: $0.from, port: $0.port, to: $0.to) })
    }
}
