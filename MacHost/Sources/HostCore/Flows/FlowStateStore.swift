import CryptoKit
import Foundation

/// Where each item currently rests in a stateful flow. The file is owner-only and holds no item
/// ids, text or sender keys: entries are keyed by a salted hash of the id, and old ones expire.
@MainActor
public final class FlowStateStore {
    public struct Entry: Codable, Equatable, Sendable {
        public var flow: UUID
        public var node: UUID
        public var since: Date
    }

    private struct FileShape: Codable {
        var salt: String
        var entries: [String: Entry]
    }

    private let url: URL
    private let now: @Sendable () -> Date
    private var salt: String
    private var entries: [String: Entry]

    public init(url: URL, maxAge: TimeInterval = 7 * 24 * 3600, now: @escaping @Sendable () -> Date = { .now }) {
        self.url = url
        self.now = now
        salt = UUID().uuidString
        entries = [:]
        guard let data = try? Data(contentsOf: url) else { return } // missing file: start empty
        guard let file = try? JSONDecoder().decode(FileShape.self, from: data) else {
            PrivateFile.quarantine(url, suffix: ".corrupt") // keep the damaged copy, start empty
            return
        }
        salt = file.salt
        let cutoff = now().addingTimeInterval(-maxAge)
        entries = file.entries.filter { $0.value.since >= cutoff }
        if entries.count != file.entries.count { save() } // don't leave expired hashes on disk
    }

    public func entry(for itemID: String) -> Entry? { entries[key(itemID)] }

    public func set(flow: UUID, node: UUID, for itemID: String) {
        entries[key(itemID)] = Entry(flow: flow, node: node, since: now())
        save()
    }

    public func clear(_ itemID: String) {
        guard entries.removeValue(forKey: key(itemID)) != nil else { return }
        save()
    }

    private func key(_ itemID: String) -> String {
        SHA256.hash(data: Data((salt + itemID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Losing state on a write failure only means an item starts its flow over.
    private func save() {
        guard let data = try? JSONEncoder().encode(FileShape(salt: salt, entries: entries)) else { return }
        try? PrivateFile.write(data, to: url)
    }
}
