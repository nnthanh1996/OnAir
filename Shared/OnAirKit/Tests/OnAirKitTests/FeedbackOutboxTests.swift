import Foundation
import Testing
@testable import OnAirKit

@MainActor
struct FeedbackOutboxTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

    private func queued(_ outbox: FeedbackOutbox) -> [String] { outbox.cache.queuedFeedback.map(\.itemId) }

    /// Records sends; fails while `failing` and can hold each send until `release()`.
    @MainActor final class Wire {
        var sent: [Message] = []
        var failing = false
        func send(_ message: Message) async throws {
            if failing { throw URLError(.notConnectedToInternet) }
            sent.append(message)
        }
        var ids: [String] { sent.compactMap { if case .feedback(let id, _) = $0 { id } else { nil } } }
    }

    @Test func offlineFeedbackIsQueuedAndSaved() {
        let d = defaults()
        let outbox = FeedbackOutbox(defaults: d)
        let wire = Wire()
        outbox.mark("a", .important, isConnected: false, send: wire.send)
        outbox.mark("b", .notImportant, isConnected: false, send: wire.send)
        #expect(queued(outbox) == ["a", "b"])
        #expect(outbox.hasQueued)
        #expect(wire.sent.isEmpty)
        // Persisted under the same key and shape as before: a fresh load sees it.
        #expect(FeedCache.load(from: d).queuedFeedback == outbox.cache.queuedFeedback)
        #expect(d.data(forKey: "feedCache") != nil)
    }

    @Test func connectedFeedbackGoesStraightOut() async {
        let outbox = FeedbackOutbox(defaults: defaults())
        let wire = Wire()
        outbox.mark("a", .important, isConnected: true, send: wire.send)
        #expect(await eventually { wire.ids == ["a"] })
        #expect(!outbox.hasQueued)
    }

    @Test func aFailedImmediateSendIsQueued() async {
        let outbox = FeedbackOutbox(defaults: defaults())
        let wire = Wire()
        wire.failing = true
        outbox.mark("a", .important, isConnected: true, send: wire.send)
        #expect(await eventually { queued(outbox) == ["a"] })
    }

    @Test func connectedFeedbackWaitsBehindTheQueueToKeepOrder() {
        let outbox = FeedbackOutbox(defaults: defaults())
        let wire = Wire()
        outbox.mark("a", .important, isConnected: false, send: wire.send)
        outbox.mark("b", .important, isConnected: true, send: wire.send)
        #expect(queued(outbox) == ["a", "b"])
        #expect(wire.sent.isEmpty)
    }

    @Test func flushSendsInOrderAndEmptiesTheQueue() async {
        let outbox = FeedbackOutbox(defaults: defaults())
        let wire = Wire()
        for id in ["a", "b", "c"] { outbox.mark(id, .important, isConnected: false, send: wire.send) }
        #expect(await outbox.flush(using: wire.send) == 3)
        #expect(wire.ids == ["a", "b", "c"])
        #expect(!outbox.hasQueued)
    }

    @Test func flushStopsAtTheFirstFailureAndKeepsTheRestInOrder() async {
        let outbox = FeedbackOutbox(defaults: defaults())
        for id in ["a", "b", "c"] { outbox.mark(id, .important, isConnected: false, send: { _ in }) }
        var attempts = 0
        let sent = await outbox.flush { _ in
            attempts += 1
            if attempts == 2 { throw URLError(.networkConnectionLost) }
        }
        #expect(sent == 1)
        #expect(queued(outbox) == ["b", "c"])
    }

    @Test func aFlushWhileFlushingIsANoOpAndMarksQueue() async {
        let outbox = FeedbackOutbox(defaults: defaults())
        let wire = Wire()
        outbox.mark("a", .important, isConnected: false, send: wire.send)
        var inner = -1
        let sent = await outbox.flush { message in
            // Mid-flush: a second flush does nothing, and new feedback queues behind.
            if inner == -1 {
                inner = await outbox.flush(using: wire.send)
                outbox.mark("b", .important, isConnected: true, send: wire.send)
            }
            try await wire.send(message)
        }
        #expect(inner == 0)
        #expect(sent == 2)
        #expect(wire.ids == ["a", "b"])
        #expect(!outbox.hasQueued)
    }

    @Test func feedSnapshotsAndResetPersist() {
        let d = defaults()
        let outbox = FeedbackOutbox(defaults: d)
        #expect(outbox.asOf == nil)
        let item = FeedItem(id: "1", bucket: .normal, source: "macApp", app: nil, title: "t", summary: "s",
                            date: .now, why: nil)
        outbox.apply(version: 3, items: [item], now: .now, firstOfConnection: true)
        #expect(outbox.items == [item])
        #expect(outbox.asOf != nil)
        #expect(FeedbackOutbox(defaults: d).items == [item])
        outbox.replace(with: FeedCache())
        #expect(FeedCache.load(from: d) == FeedCache())
    }

    @Test func anInitialCacheIsShownButNotSaved() {
        let d = defaults()
        let seed = FeedCache(version: 1, items: [], asOf: .now)
        let outbox = FeedbackOutbox(defaults: d, initial: seed)
        #expect(outbox.cache == seed)
        #expect(d.data(forKey: "feedCache") == nil)
    }
}
