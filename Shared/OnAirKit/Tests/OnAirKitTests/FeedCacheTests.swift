import Foundation
import Testing
@testable import OnAirKit

struct FeedCacheTests {
    let item = FeedItem(id: "a", bucket: .high, source: "macApp", app: nil, title: "t", summary: "s", date: .now, why: nil)

    private func fresh() -> FeedCache { FeedCache.load(from: UserDefaults(suiteName: UUID().uuidString)!) }

    @Test func olderSnapshotsAreIgnored() {
        var c = fresh()
        c.apply(version: 5, items: [item], now: .now); c.apply(version: 4, items: [], now: .now)
        #expect(c.items == [item] && c.version == 5)
    }

    @Test func equalVersionIsNeverReplaced() {
        var c = fresh()
        let now = Date.now
        c.apply(version: 5, items: [item], now: now)
        c.apply(version: 5, items: [], now: now.addingTimeInterval(600))
        #expect(c.items == [item])
    }

    @Test func newerSnapshotReplacesAndStampsAsOf() {
        var c = fresh()
        let now = Date.now
        c.apply(version: 1, items: [], now: now)
        c.apply(version: 2, items: [item], now: now.addingTimeInterval(5))
        #expect(c.items == [item] && c.version == 2 && c.asOf == now.addingTimeInterval(5))
    }

    @Test func versionResetAfterMacRestartIsAccepted() {          // Mac restarts → version counter restarts at 1
        var c = fresh()
        c.apply(version: 50, items: [item], now: .now); c.apply(version: 1, items: [], now: .now.addingTimeInterval(120))
        #expect(c.items.isEmpty)
    }

    @Test func lowerVersionWithin60SecondsIsIgnored() {
        var c = fresh()
        let now = Date.now
        c.apply(version: 50, items: [item], now: now)
        c.apply(version: 1, items: [], now: now.addingTimeInterval(30))
        #expect(c.items == [item] && c.version == 50)
    }

    // MARK: First snapshot of a connection

    @Test func firstOfConnectionTakesALowerVersionWithin60Seconds() {   // Mac restarted quickly
        var c = fresh()
        let now = Date.now
        c.apply(version: 50, items: [item], now: now)
        c.apply(version: 1, items: [], now: now.addingTimeInterval(10), firstOfConnection: true)
        #expect(c.items.isEmpty && c.version == 1 && c.asOf == now.addingTimeInterval(10))
    }

    @Test func firstOfConnectionReplacesAnEqualVersion() {
        var c = fresh()
        let now = Date.now
        c.apply(version: 5, items: [item], now: now)
        c.apply(version: 5, items: [], now: now.addingTimeInterval(1), firstOfConnection: true)
        #expect(c.items.isEmpty && c.version == 5 && c.asOf == now.addingTimeInterval(1))
    }

    @Test func afterTheFirstSnapshotTheUsualRulesApplyAgain() {
        var c = fresh()
        let now = Date.now
        c.apply(version: 50, items: [], now: now)
        c.apply(version: 3, items: [item], now: now.addingTimeInterval(5), firstOfConnection: true)
        c.apply(version: 2, items: [], now: now.addingTimeInterval(10))  // stale frame within 60 s
        #expect(c.items == [item] && c.version == 3)
        c.apply(version: 3, items: [], now: now.addingTimeInterval(15))  // equal: kept
        #expect(c.items == [item])
        c.apply(version: 4, items: [], now: now.addingTimeInterval(20))
        #expect(c.items.isEmpty && c.version == 4)
    }

    @Test func firstOfConnectionKeepsQueuedFeedback() {
        var c = fresh()
        c.enqueue("x", .important)
        c.apply(version: 1, items: [item], now: .now, firstOfConnection: true)
        #expect(c.queuedFeedback == [FeedCache.Queued(itemId: "x", signal: .important)])
    }

    @Test func feedbackQueueSurvivesRelaunchAndIsBounded() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        var c = FeedCache.load(from: d)
        for i in 0..<150 { c.enqueue("i\(i)", .important) }
        c.save(to: d)
        let back = FeedCache.load(from: d)
        #expect(back.queuedFeedback.count == 100 && back.queuedFeedback.last?.itemId == "i149")
        #expect(back.queuedFeedback.first?.itemId == "i50")
    }

    @Test func cacheRoundTripsItems() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        var c = FeedCache.load(from: d)
        c.apply(version: 3, items: [item], now: .now)
        c.save(to: d)
        #expect(FeedCache.load(from: d) == c)
    }
}
