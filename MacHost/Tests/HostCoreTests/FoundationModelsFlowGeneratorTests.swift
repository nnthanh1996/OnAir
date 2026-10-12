import Foundation
import FoundationModels
import Testing
import OnAirFlow
@testable import HostCore

@Suite struct FoundationModelsFlowGeneratorTests {
    @Test func theGeneratedShapeMapsToASpecThatBuilds() throws {
        let rule = GeneratedRule(
            name: "Quiet Slack", scope: .feed,
            blocks: [
                GeneratedBlock(key: "a", kind: "cond.app", settings: [GeneratedSetting(name: "app", value: "Slack")]),
                GeneratedBlock(key: "b", kind: "action.mute", settings: []),
            ],
            links: [GeneratedLink(from: "start", port: "next", to: "a"), GeneratedLink(from: "a", port: "yes", to: "b")])
        let flow = try rule.spec.build()
        #expect(flow.scope == .feed)
        #expect(flow.status == .draft)
        #expect(flow.nodes.map(\.kind) == ["trigger.notification", "cond.app", "action.mute"])
    }

    @Test func theApprovalScopeMaps() {
        let rule = GeneratedRule(name: "n", scope: .approval, blocks: [], links: [])
        #expect(rule.spec.scope == .approval)
    }

    @Test func theKindChoicesAreExactlyTheCatalogsNonTriggerKinds() {
        #expect(!Catalog.v1.authorableKinds.isEmpty)
        #expect(Catalog.v1.authorableKinds.allSatisfy { $0.category != .trigger })
    }

    @Test func explainsWhyItCannotRunWhenAppleIntelligenceIsOff() {
        let generator = FoundationModelsFlowGenerator()
        if SystemLanguageModel.default.availability == .available {
            #expect(generator.unavailableReason == nil)
        } else {
            #expect(generator.unavailableReason?.contains("by hand") == true)
        }
    }

    // Live: needs Apple Intelligence on this Mac. Whatever the model says, the outcome is either
    // a valid draft or an AuthoringFailure, never anything else.
    @Test(.enabled(if: SystemLanguageModel.default.availability == .available))
    func aRealSentenceYieldsAValidDraftOrAReason() async throws {
        do {
            let flow = try await FoundationModelsFlowGenerator()
                .generate(prompt: "Mute notifications from Slack", catalog: .v1)
            #expect(flow.status == .draft)
            #expect(FlowValidator.validate(flow).isValid)
        } catch is AuthoringFailure {
            // Rejected with a reason: acceptable.
        }
    }
}
