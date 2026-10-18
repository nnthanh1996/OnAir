import CryptoKit
import Foundation
import os

/// Answers the user gave on the watch, kept for a while so "Answered before" can reuse them.
/// The file is owner-only and holds a salted hash of app + command, never the command itself.
/// Callers record only the user's own watch answers, never an auto-answer or a high-risk prompt's.
public final class AnswerMemory: Sendable {
    struct Entry: Codable, Equatable { var answer: String; var at: Date; var expires: Date }
    struct FileShape: Codable { var salt: String; var entries: [String: Entry] }

    private let url: URL
    private let maxAge: TimeInterval
    private let now: @Sendable () -> Date
    private let state: OSAllocatedUnfairLock<FileShape>

    /// `maxAge` caps how long any answer is kept, whatever `ttl` a caller asks for.
    public init(url: URL, maxAge: TimeInterval = 7200, now: @escaping @Sendable () -> Date = { .now }) {
        self.url = url
        self.maxAge = maxAge
        self.now = now
        var shape = FileShape(salt: UUID().uuidString, entries: [:])
        var dropped = false
        if let data = try? Data(contentsOf: url) {
            if let file = try? JSONDecoder().decode(FileShape.self, from: data) {
                let t = now()
                shape = file
                shape.entries = file.entries.filter { $0.value.expires > t }
                dropped = shape.entries.count != file.entries.count
            } else {
                PrivateFile.quarantine(url, suffix: ".corrupt") // keep the damaged copy, start empty
            }
        }
        state = OSAllocatedUnfairLock(initialState: shape)
        if dropped { save(shape) } // don't leave expired hashes on disk
    }

    /// "  RM   -rf x " and "rm -rf x" are the same command.
    public static func normalize(_ command: String) -> String {
        command.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Keeps `answer` ("allow" or "deny"; anything else is ignored) for `ttl`, at most `maxAge`.
    public func remember(app: String?, command: String, answer: String, ttl: TimeInterval) {
        guard answer == "allow" || answer == "deny", ttl > 0 else { return }
        let t = now()
        let expires = t.addingTimeInterval(min(ttl, maxAge))
        state.withLock { s in
            s.entries = s.entries.filter { $0.value.expires > t }
            s.entries[Self.key(s.salt, app, command)] = Entry(answer: answer, at: t, expires: expires)
            save(s) // under the lock, so two writes never land out of order
        }
    }

    /// The remembered answer, if it is still valid and was given inside `within`.
    public func answer(app: String?, command: String, within: TimeInterval) -> String? {
        let t = now()
        return state.withLock { s in
            guard let e = s.entries[Self.key(s.salt, app, command)], e.expires > t,
                  e.at >= t.addingTimeInterval(-within) else { return nil }
            return e.answer
        }
    }

    private static func key(_ salt: String, _ app: String?, _ command: String) -> String {
        let text = salt + (app ?? "").lowercased() + "|" + normalize(command)
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Losing a remembered answer only means the watch is asked again.
    private func save(_ shape: FileShape) {
        guard let data = try? JSONEncoder().encode(shape) else { return }
        try? PrivateFile.write(data, to: url)
    }
}
