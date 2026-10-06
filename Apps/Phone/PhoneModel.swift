import Foundation
import Observation
import OnAirKit
import OSLog
import UIKit

/// Connection and feedback events only; feed titles and summaries are never logged.
private let log = Logger(subsystem: "com.alannguyen.onair", category: "phone")

/// The iPhone as a device of its own: paired with the Mac (role `.phone`), it keeps the Mac's
/// feed (cached so it shows offline too), sends swipe feedback (queued while offline), and hands
/// the watch a pairing code of its own, so one QR scan pairs both.
@MainActor @Observable
final class PhoneModel {
    @ObservationIgnored let session: MacSession
    /// One spoken request at a time, for Siri's "Ask OnAir".
    @ObservationIgnored let voice: VoiceTurn
    @ObservationIgnored private let bridge: WatchBridge
    @ObservationIgnored private let defaults: UserDefaults

    private var cache: FeedCache {
        didSet { cache.save(to: defaults) }
    }

    var items: [FeedItem] { cache.items }
    /// When the shown feed arrived from the Mac; nil before the first one.
    var asOf: Date? { cache.asOf == .distantPast ? nil : cache.asOf }
    var isConnected: Bool { session.isConnected }
    var isPaired: Bool { session.mac != nil }
    var status: MacSession.Status { session.status }
    /// Pairing progress and errors ("Approve this device on your Mac", …).
    var notice: String? { linkProblem ?? session.notice }
    /// A scanned or pasted text that isn't a pairing link at all.
    private var linkProblem: String?

    /// The Mac (by public key) whose watch pairing code should go to the watch once this iPhone
    /// is connected to it. Set by `pair(with:)`, cleared when the code is handed over.
    @ObservationIgnored private var pendingWatchHandoff: Data?
    /// The first feed of each connection is the Mac's current state: taken whatever its version
    /// (frames are signed and replay-checked, so it can't be a stale one).
    @ObservationIgnored private var awaitingFirstFeed = false
    @ObservationIgnored private var flushing = false

    init(bridge: WatchBridge) {
        self.bridge = bridge
        let defaults = UserDefaults(suiteName: "phone.mac")!
        self.defaults = defaults
        let session = MacSession(role: .phone, deviceName: { UIDevice.current.name }, defaults: defaults)
        self.session = session
        voice = VoiceTurn(
            send: { try await session.send($0) },
            isPaired: { session.mac != nil },
            waitUntilConnected: { await session.waitUntilConnected(timeout: $0) }
        )
        cache = FeedCache.load(from: defaults)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedFeed") { cache = Self.seed }
        #endif

        session.onSessionStart = { [weak self] in self?.awaitingFirstFeed = true }
        session.onConnected = { [weak self] send in
            guard let self else { return }
            await self.flush(using: send)
            if let pending = self.pendingWatchHandoff, self.session.mac?.macPublicKey == pending {
                try? await send(.watchCodeRequest)
            }
        }
        session.onMessage = { [weak self] message in self?.handle(message) }
        session.onStatusChange = { [weak self] in
            guard let self else { return }
            guard self.session.isConnected else {
                self.voice.connectionLost() // Siri hears "lost" now, not after the wait
                return
            }
            // Feedback queued while the connection was still being set up goes now.
            guard !self.cache.queuedFeedback.isEmpty else { return }
            Task { await self.flush(using: self.session.send) }
        }
        session.onForgotten = { [weak self] in
            // The Mac dropped this iPhone: its feed and pending feedback belong to that pairing.
            self?.cache = FeedCache()
            self?.pendingWatchHandoff = nil
        }
    }

    func connect() { session.connect() }
    func disconnect() { session.disconnect() }

    // MARK: Pairing

    /// Registers this iPhone with the Mac in `url` (the user approves it there), then asks that
    /// Mac for a watch pairing code and hands it to the watch, which registers itself (a second
    /// approval on the Mac). The watch hand-off is skipped when there's no watch app to reach or
    /// the watch is already paired with this Mac.
    func pair(with url: URL) async {
        guard let info = PairingInfo(url: url) else {
            return linkProblem = "That isn't a OnAir pairing code. Use the QR code from Pair a device… on your Mac."
        }
        linkProblem = nil
        let fingerprint = (try? info.macKey().keyId.prefix(8)).map(String.init)
        let watchHasThisMac = fingerprint != nil && bridge.pairedWatch?.mac?.fingerprint == fingerprint
        // Set before pairing: a successful pairing reconnects at once, and that connection
        // asks for the watch's code.
        pendingWatchHandoff = bridge.canHandOffToWatch && !watchHasThisMac ? info.macPublicKey : nil
        await session.pair(with: url, apnsToken: nil)
        if session.mac?.macPublicKey != info.macPublicKey { pendingWatchHandoff = nil } // not paired
    }

    /// `link` as text (scanned or pasted).
    func pair(withLink link: String) async {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link) else {
            return linkProblem = "That isn't a OnAir pairing code. Use the QR code from Pair a device… on your Mac."
        }
        await pair(with: url)
    }

    // MARK: Feed

    private func handle(_ message: Message) {
        switch message {
        case .feed(let version, let items):
            if awaitingFirstFeed {
                awaitingFirstFeed = false
                // Forget the old counter: the Mac may have restarted and begun again at 0.
                cache.version = Int.min
                cache.asOf = .distantPast
            }
            cache.apply(version: version, items: items, now: .now)
            log.info("Feed v\(version, privacy: .public): \(items.count, privacy: .public) items")
        case .watchCode(let token, let expiresAt):
            handOff(token: token, expiresAt: expiresAt)
        case .error(let code, _):
            log.error("Mac error \(code, privacy: .public)")
        case .answer(let askId, let reply):
            if !voice.deliver(askId: askId, reply: reply) {
                log.info("Late voice answer dropped") // Siri already gave up; never log its words
            }
        default:
            break
        }
    }

    private func handOff(token: String, expiresAt: Date) {
        guard let mac = session.mac, pendingWatchHandoff == mac.macPublicKey else { return }
        pendingWatchHandoff = nil
        let info = PairingInfo(hosts: mac.hosts, port: mac.port, macPublicKey: mac.macPublicKey,
                               token: token, expiresAt: expiresAt)
        bridge.send(info.url.absoluteString)
        log.info("Watch pairing code handed to the watch")
    }

    // MARK: Feedback

    /// Tells the Mac how the user rated `item`: now when connected, otherwise with the next
    /// connection (at most `FeedCache.maxQueued` wait; the oldest go first).
    func mark(_ item: FeedItem, _ signal: FeedSignal) {
        guard session.isConnected, !flushing, cache.queuedFeedback.isEmpty else {
            return cache.enqueue(item.id, signal)
        }
        Task {
            do {
                try await session.send(.feedback(itemId: item.id, signal: signal))
            } catch {
                cache.enqueue(item.id, signal)
            }
        }
    }

    /// Sends queued feedback in order, stopping at the first failure (the rest wait for the
    /// next connection).
    private func flush(using send: (Message) async throws -> Void) async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        var sent = 0
        while let next = cache.queuedFeedback.first {
            do {
                try await send(.feedback(itemId: next.itemId, signal: next.signal))
            } catch {
                break
            }
            if cache.queuedFeedback.first == next { cache.queuedFeedback.removeFirst() }
            sent += 1
        }
        if sent > 0 { log.info("Sent \(sent, privacy: .public) queued feedback") }
    }

    #if DEBUG
    /// Sample feed for screenshots and previews (`-seedFeed`).
    static var seed: FeedCache {
        let now = Date.now
        func item(_ id: String, _ bucket: Bucket, _ source: String, _ app: String?, _ title: String,
                  _ summary: String, _ minutesAgo: Double, _ why: String?) -> FeedItem {
            FeedItem(id: id, bucket: bucket, source: source, app: app.map { SourceApp(name: $0, icon: nil) },
                     title: title, summary: summary, date: now.addingTimeInterval(-minutesAgo * 60), why: why)
        }
        return FeedCache(version: 1, items: [
            item("1", .urgent, "claudeCode", "Terminal", "Claude Code needs approval",
                 "Run the migration on the staging database?", 2, "Approval"),
            item("2", .high, "macApp", "Slack", "Jordan in #release",
                 "Build 412 is green, ready when you are", 9, "You usually mark Slack important"),
            item("3", .normal, "macApp", "Mail", "Invoice from Studio North",
                 "October invoice attached", 34, nil),
            item("4", .normal, "terminal", "Terminal", "Tests finished",
                 "212 passed in 41 s", 52, nil),
            item("5", .low, "macApp", "Music", "Now playing", "Album finished", 80, nil),
        ], asOf: now.addingTimeInterval(-60))
    }
    #endif
}
