import Foundation
import Testing
import OnAirKit
@testable import HostCore

struct ModelStageTests {
    func item(_ id: String, kind: ActivityEvent.Kind = .notification, bucket: Bucket = .normal, rule: Bool = false) -> RankedItem {
        RankedItem(event: ActivityEvent(id: id, source: .macApp, kind: kind, bundleID: "a", appName: nil, sender: nil,
                                        title: "T\(id)", body: "B\(id)", date: .now, grouped: 1),
                   score: 50, bucket: bucket, summary: "B\(id)", ruleHit: rule, why: nil)
    }
    func stage(_ f: @escaping @Sendable ([ModelInput]) async throws -> [ModelOutput]) -> ModelStage {
        ModelStage(model: FakeRankingModel { batch, _ in try await f(batch) })
    }

    @Test func approvalsNeverReachTheModelAndKeepTheirText() async {
        let seen = Box<[String]>([])
        let s = stage { batch in seen.value += batch.map(\.id); return batch.map { ModelOutput(id: $0.id, nudge: -1, summary: "x") } }
        let out = await s.apply(to: [item("a", kind: .approval, bucket: .urgent), item("n")], learnerBias: { _ in 0 }, examples: [])
        #expect(seen.value == ["n"])
        #expect(out[0].bucket == .urgent && out[0].summary == "Ba")
        #expect(out[1].bucket == .low)
    }
    @Test func promotionToUrgentNeedsARuleOrLearnedWeight() async {
        let s = stage { $0.map { ModelOutput(id: $0.id, nudge: 1, summary: "s") } }
        let hi = [item("1", bucket: .high), item("2", bucket: .high, rule: true)]
        let out = await s.apply(to: hi, learnerBias: { _ in 0 }, examples: [])
        #expect(out[0].bucket == .high && out[1].bucket == .urgent)
        let learned = await s.apply(to: [item("1", bucket: .high)], learnerBias: { _ in 1 }, examples: [])
        #expect(learned[0].bucket == .urgent)
    }
    @Test func urgentIsCappedAtThree() async {
        let s = stage { $0.map { ModelOutput(id: $0.id, nudge: 1, summary: "s") } }
        let items = (1...6).map { item("\($0)", bucket: .high, rule: true) }
        let out = await s.apply(to: items, learnerBias: { _ in 0 }, examples: [])
        #expect(out.filter { $0.bucket == .urgent }.count == 3)
    }
    @Test func alreadyUrgentItemsCountTowardsTheCap() async {
        let s = stage { $0.map { ModelOutput(id: $0.id, nudge: 0, summary: "s") }.map { _ in ModelOutput(id: "h", nudge: 1, summary: "s") } }
        let items = [item("u1", bucket: .urgent, rule: true), item("u2", bucket: .urgent, rule: true),
                     item("u3", bucket: .urgent, rule: true), item("h", bucket: .high, rule: true)]
        let out = await s.apply(to: items, learnerBias: { _ in 0 }, examples: [])
        #expect(out[3].bucket == .high)
    }
    @Test func failureOrTimeoutFallsBackToRules() async {
        let items = [item("1"), item("2")]
        #expect(await stage { _ in throw URLError(.badServerResponse) }.apply(to: items, learnerBias: { _ in 0 }, examples: []) == items)
    }
    @Test func hangingModelTimesOutAndLeavesItemsUnchanged() async {
        let hang = ModelStage(model: FakeRankingModel { _, _ in
            try await Task.sleep(for: .seconds(60))
            return []
        }, timeout: .milliseconds(50))
        let items = [item("1"), item("2")]
        let start = ContinuousClock.now
        let out = await hang.apply(to: items, learnerBias: { _ in 0 }, examples: [])
        #expect(out == items)
        #expect(ContinuousClock.now - start < .seconds(5))
    }
    @Test func hostileOutputIsContained() async {
        let long = String(repeating: "x", count: 500)
        let s = stage { _ in [ModelOutput(id: "1", nudge: 99, summary: long), ModelOutput(id: "ghost", nudge: 1, summary: "evil")] }
        let out = await s.apply(to: [item("1")], learnerBias: { _ in 0 }, examples: [])
        #expect(out[0].summary.count == 80 && out[0].bucket == .high)
    }
    @Test func duplicateIDsFirstWinsAndBlankSummaryIgnored() async {
        let s = stage { _ in [ModelOutput(id: "1", nudge: 0, summary: "   "), ModelOutput(id: "1", nudge: 1, summary: "second")] }
        let out = await s.apply(to: [item("1")], learnerBias: { _ in 0 }, examples: [])
        #expect(out[0].summary == "B1" && out[0].bucket == .normal)
    }
    @Test func batchesOfTwenty() async {
        let sizes = Box<[Int]>([])
        let s = stage { sizes.value.append($0.count); return [] }
        _ = await s.apply(to: (1...45).map { item("\($0)") }, learnerBias: { _ in 0 }, examples: [])
        #expect(sizes.value == [20, 20, 5])
    }
}
final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }
