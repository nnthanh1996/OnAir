import Foundation
import Testing
import OnAirFlow
@testable import HostCore

private actor Calls {
    private(set) var prompts: [String] = []
    func record(_ prompt: String) { prompts.append(prompt) }
    var count: Int { prompts.count }
}

private struct FakeGenerator: FlowGenerator {
    var unavailableReason: String?
    let calls = Calls()
    let result: @Sendable (String) async throws -> Flow

    init(unavailableReason: String? = nil, result: @escaping @Sendable (String) async throws -> Flow) {
        self.unavailableReason = unavailableReason
        self.result = result
    }

    func generate(prompt: String, catalog: Catalog) async throws -> Flow {
        await calls.record(prompt)
        return try await result(prompt)
    }
}

@MainActor
@Suite struct FlowAuthoringTests {
    private func make(_ generator: FakeGenerator) -> (FlowAuthoringModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        return (FlowAuthoringModel(store: store, generator: generator), store, url)
    }

    @Test func aValidRuleIsSavedAsADisabledDraftAndReviewed() async throws {
        var enabled = FlowBuilder.muteAll(name: "Mute everything")
        enabled.status = .enabled
        let generated = enabled
        let (model, store, url) = make(FakeGenerator { _ in generated })
        defer { removeFlowTestDir(url) }
        model.prompt = "mute everything"
        await model.generate()
        guard case .review(let review) = model.phase else { Issue.record("expected review, got \(model.phase)"); return }
        #expect(store.flows.count == 1)
        #expect(store.flows[0].status == .draft)
        #expect(review.flow.id == store.flows[0].id)
        #expect(review.blocks.contains { $0.hasPrefix("Mute") })
        #expect(review.warnings.isEmpty)
    }

    @Test func aRuleThatActsOnItsOwnStaysADraftAndWarns() async throws {
        let (model, store, url) = make(FakeGenerator { _ in FlowBuilder.quietApprovals() })
        defer { removeFlowTestDir(url) }
        model.prompt = "auto allow low risk"
        await model.generate()
        guard case .review(let review) = model.phase else { Issue.record("expected review"); return }
        #expect(review.warnings.count == 1)
        #expect(review.warnings[0].contains("Auto-allow"))
        #expect(store.enabled(.approval).isEmpty)
    }

    @Test func invalidOutputIsRejectedAndNothingIsSaved() async throws {
        // No trigger, nothing connected: whatever a generator returns, the model checks it again.
        let (model, store, url) = make(FakeGenerator { _ in Flow(name: "Broken", scope: .feed) })
        defer { removeFlowTestDir(url) }
        model.prompt = "do something"
        await model.generate()
        guard case .failed(let text) = model.phase else { Issue.record("expected failure"); return }
        #expect(!text.isEmpty)
        #expect(store.flows.isEmpty)
    }

    @Test func aWrongScopeBlockIsRejected() async throws {
        // cond.risk belongs to approval rules; put it in a notification rule.
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        b.link(t, to: c)
        let flow = b.flow(scope: .feed)
        let (model, store, url) = make(FakeGenerator { _ in flow })
        defer { removeFlowTestDir(url) }
        model.prompt = "risk"
        await model.generate()
        guard case .failed = model.phase else { Issue.record("expected failure"); return }
        #expect(store.flows.isEmpty)
    }

    @Test func aGeneratorErrorIsShownAndNothingIsSaved() async throws {
        let (model, store, url) = make(FakeGenerator { _ in throw AuthoringFailure.noBlocks })
        defer { removeFlowTestDir(url) }
        model.prompt = "gibberish"
        await model.generate()
        #expect(model.phase == .failed(AuthoringFailure.noBlocks.errorDescription!))
        #expect(store.flows.isEmpty)
    }

    @Test func anUnknownErrorGetsAGenericMessageWithoutItsText() async throws {
        struct Leaky: Error, LocalizedError { var errorDescription: String? { "the prompt was: mute my bank" } }
        let (model, _, url) = make(FakeGenerator { _ in throw Leaky() })
        defer { removeFlowTestDir(url) }
        model.prompt = "x"
        await model.generate()
        guard case .failed(let text) = model.phase else { Issue.record("expected failure"); return }
        #expect(!text.contains("bank"))
    }

    @Test func aBlankSentenceNeverReachesTheGenerator() async throws {
        let generator = FakeGenerator { _ in FlowBuilder.muteAll() }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "  \n "
        #expect(!model.canGenerate)
        await model.generate()
        #expect(await generator.calls.count == 0)
        #expect(model.phase == .idle)
        #expect(store.flows.isEmpty)
    }

    @Test func anUnavailableGeneratorIsExplainedAndNeverCalled() async throws {
        let generator = FakeGenerator(unavailableReason: "Turn on Apple Intelligence") { _ in FlowBuilder.muteAll() }
        let (model, _, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute slack"
        #expect(model.unavailableReason == "Turn on Apple Intelligence")
        #expect(!model.canGenerate)
        await model.generate()
        #expect(await generator.calls.count == 0)
    }

    @Test func theGeneratorSeesOnlyTheCleanedSentence() async throws {
        let generator = FakeGenerator { _ in FlowBuilder.muteAll() }
        let (model, _, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "  mute slack  \n"
        await model.generate()
        #expect(await generator.calls.prompts == ["mute slack"])

        model.reset()
        model.prompt = String(repeating: "a", count: 1000)
        await model.generate()
        let second = await generator.calls.prompts.last
        #expect(second?.count == FlowPrompt.maxRequestLength)
    }

    @Test func aGeneratedIdCannotReplaceAnExistingRule() async throws {
        let existing = FlowBuilder.muteAll(name: "Mine")
        var clash = FlowBuilder.muteAll(name: "AI")
        clash.id = existing.id
        let generated = clash
        let (model, store, url) = make(FakeGenerator { _ in generated })
        defer { removeFlowTestDir(url) }
        try store.save(existing)
        model.prompt = "mute"
        await model.generate()
        #expect(store.flows.count == 2)
        #expect(store.flows.first { $0.id == existing.id }?.name == "Mine")
    }

    @Test func aNewRuleIsOrderedAfterTheEnabledRulesOfItsScope() async throws {
        let (model, store, url) = make(FakeGenerator { _ in FlowBuilder.muteAll(name: "AI", priority: 0) })
        defer { removeFlowTestDir(url) }
        try store.save(FlowBuilder.muteAll(name: "First", priority: 4))
        let first = store.flows[0].id
        try store.enable(first, confirmingRisk: false)
        model.prompt = "mute"
        await model.generate()
        #expect(store.flows.first { $0.name == "AI" }?.priority == 5)
    }

    @Test func aSecondGenerateWhileBusyIsIgnored() async throws {
        let generator = FakeGenerator { _ in
            try? await Task.sleep(for: .milliseconds(150))
            return FlowBuilder.muteAll()
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        let first = Task { await model.generate() }
        await Task.yield()
        #expect(model.phase == .generating)
        await model.generate()
        await first.value
        #expect(await generator.calls.count == 1)
        #expect(store.flows.count == 1)
    }

    @Test func aCancelledGenerationSavesNothing() async throws {
        let generator = FakeGenerator { _ in
            // Ignores cancellation on purpose: the model must not save a result nobody is waiting for.
            _ = try? await Task.sleep(for: .milliseconds(100))
            return FlowBuilder.muteAll()
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        let running = Task { await model.generate() }
        await Task.yield()
        running.cancel()
        await running.value
        #expect(model.phase == .idle)
        #expect(store.flows.isEmpty)
    }

    @Test func resetClearsTheSheet() async throws {
        let (model, _, url) = make(FakeGenerator { _ in FlowBuilder.muteAll() })
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        await model.generate()
        model.reset()
        #expect(model.phase == .idle)
        #expect(model.prompt.isEmpty)
    }

    // A save that fails reports it and shows no review. FlowStore blocks saves when flows.json
    // exists but cannot be read (chmod 000), the same trick as FlowStoreTests. (A read-only folder
    // does not work: PrivateFile.write tightens the folder back to 0700 first.)
    @Test func aFailedSaveIsReportedWithoutAReview() async throws {
        let url = flowTestURL()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            removeFlowTestDir(url)
        }
        let seed = FlowStore(url: url)
        try seed.save(FlowBuilder.muteAll())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let store = FlowStore(url: url)
        let model = FlowAuthoringModel(store: store, generator: FakeGenerator { _ in FlowBuilder.muteAll() })
        model.prompt = "mute"
        await model.generate()
        #expect(model.phase == .failed("Couldn't save the rule"))
        #expect(store.flows.isEmpty)
    }

    @Test func resetDuringGenerationDiscardsTheLateResult() async throws {
        let generator = FakeGenerator { _ in
            try? await Task.sleep(for: .milliseconds(100))
            return FlowBuilder.muteAll()
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        let running = Task { await model.generate() }
        try await Task.sleep(for: .milliseconds(20))
        model.reset()
        await running.value
        #expect(store.flows.isEmpty)
        #expect(model.phase == .idle)
    }

    @Test func aNewGenerateAfterResetWinsOverTheStaleOne() async throws {
        let generator = FakeGenerator { prompt in
            if prompt == "first" { try? await Task.sleep(for: .milliseconds(150)) }
            return FlowBuilder.muteAll(name: prompt)
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "first"
        let stale = Task { await model.generate() }
        try await Task.sleep(for: .milliseconds(20))
        model.reset()
        model.prompt = "second"
        await model.generate()
        await stale.value
        guard case .review = model.phase else { Issue.record("expected review, got \(model.phase)"); return }
        #expect(store.flows.count == 1)
        #expect(store.flows[0].name == "second")
    }

    @Test func anUnavailableErrorShowsItsReason() async throws {
        let (model, _, url) = make(FakeGenerator { _ in throw FlowGeneratorUnavailable("Model is still downloading") })
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        await model.generate()
        #expect(model.phase == .failed("Model is still downloading"))
    }
}
