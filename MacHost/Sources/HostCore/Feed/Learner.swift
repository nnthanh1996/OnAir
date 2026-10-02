import Foundation
import Observation
import OnAirKit

/// Decaying per-sender feedback weights (stage 3 of the feed pipeline).
/// Never logs keys or text: keys contain sender names.
@MainActor @Observable
public final class Learner {
    public struct Event: Codable, Sendable, Equatable {
        public var key: String
        public var signal: FeedSignal
        public var date: Date
        public init(key: String, signal: FeedSignal, date: Date) {
            self.key = key; self.signal = signal; self.date = date
        }
    }

    public static let quietUntil = 5
    public static let halfLife: TimeInterval = 21 * 86_400
    static let maxEvents = 2_000

    public private(set) var eventCount: Int = 0
    public private(set) var lastProblem: String?

    @ObservationIgnored private var events: [Event] = []
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(file: URL, now: @escaping @Sendable () -> Date = { .now }) {
        self.file = file
        self.now = now
        load()
    }

    public static func key(bundleID: String?, source: String, sender: String?) -> String {
        "\(bundleID ?? source)|\(sender ?? "")"
    }

    public func record(key: String, signal: FeedSignal) {
        events.append(Event(key: key, signal: signal, date: now()))
        if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
        eventCount = events.count
        save()
    }

    public func bias(for key: String) -> Int {
        guard events.count >= Self.quietUntil else { return 0 }
        let t = now()
        var score = score(for: key, at: t)
        if let bar = key.firstIndex(of: "|"), key.index(after: bar) != key.endIndex {
            let appKey = String(key[...bar])
            score += 0.5 * self.score(for: appKey, at: t)
        }
        if score >= 1.5 { return 1 }
        if score <= -1.5 { return -1 }
        return 0
    }

    public func examples(limit: Int) -> [Event] {
        guard limit > 0 else { return [] }
        return Array(events.filter { $0.signal == .important || $0.signal == .notImportant }
            .sorted { $0.date > $1.date }.prefix(limit))
    }

    public func reset() {
        events = []
        eventCount = 0
        save()
    }

    // MARK: - Private

    private func score(for key: String, at t: Date) -> Double {
        events.reduce(0) { sum, e in
            guard e.key == key else { return sum }
            let age = max(0, t.timeIntervalSince(e.date))
            return sum + Self.weight(e.signal) * pow(0.5, age / Self.halfLife)
        }
    }

    private static func weight(_ s: FeedSignal) -> Double {
        switch s {
        case .important: 1
        case .notImportant: -1
        case .opened: 0.3
        case .dismissed: -0.3
        }
    }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        do {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            events = try decoder.decode([Event].self, from: data)
            if events.count > Self.maxEvents { events.removeFirst(events.count - Self.maxEvents) }
            eventCount = events.count
        } catch {
            var dest = URL(fileURLWithPath: file.path + ".damaged")
            var n = 1
            while fm.fileExists(atPath: dest.path) {
                n += 1
                dest = URL(fileURLWithPath: file.path + ".\(n).damaged")
            }
            try? fm.moveItem(at: file, to: dest)
            events = []
            eventCount = 0
            lastProblem = "Learning history was damaged; starting over (a copy was kept)."
        }
    }

    private func save() {
        let fm = FileManager.default
        let dir = file.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // also an older folder
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(events)
            // Created 0600 from the start, then swapped in atomically: never briefly world-readable.
            let temp = dir.appending(path: ".\(file.lastPathComponent).\(UUID().uuidString).tmp")
            guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard rename(temp.path, file.path) == 0 else {
                try? fm.removeItem(at: temp)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            lastProblem = "Couldn't save learning history."
        }
    }
}
