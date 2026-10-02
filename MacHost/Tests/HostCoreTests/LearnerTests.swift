import Foundation
import Testing
import OnAirKit
@testable import HostCore

final class LearnerClock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { t }
}

@MainActor
struct LearnerTests {
    /// Own folder per test: saving tightens the folder to 0700, which must never hit the shared temp dir.
    func file() -> URL { FileManager.default.temporaryDirectory.appending(path: "learner-\(UUID().uuidString)/feedback.json") }

    @Test func quietUntilEnoughEvents() {
        let c = LearnerClock(); let l = Learner(file: file(), now: c.now)
        for _ in 0..<4 { l.record(key: "slack|", signal: .important) }
        #expect(l.bias(for: "slack|") == 0)
        l.record(key: "slack|", signal: .important)
        #expect(l.bias(for: "slack|") == 1)
    }
    @Test func notImportantPullsDownAndIsBoundedToOneBucket() {
        let c = LearnerClock(); let l = Learner(file: file(), now: c.now)
        for _ in 0..<30 { l.record(key: "ads|", signal: .notImportant) }
        #expect(l.bias(for: "ads|") == -1)
    }
    @Test func weightsDecayOverWeeks() {
        let c = LearnerClock(); let l = Learner(file: file(), now: c.now)
        for _ in 0..<6 { l.record(key: "k|", signal: .important) }
        #expect(l.bias(for: "k|") == 1)
        c.t += 90 * 86_400
        #expect(l.bias(for: "k|") == 0)
    }
    @Test func persistsAndSurvivesCorruption() throws {
        let f = file(); let c = LearnerClock()
        let a = Learner(file: f, now: c.now); a.record(key: "k|", signal: .important)
        #expect(Learner(file: f, now: c.now).eventCount == 1)
        try Data("not json".utf8).write(to: f)
        let b = Learner(file: f, now: c.now)
        #expect(b.eventCount == 0 && b.lastProblem != nil)
        let moved = try FileManager.default.contentsOfDirectory(atPath: f.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(f.lastPathComponent) && $0.hasSuffix(".damaged") }
        #expect(moved.count == 1)
    }
    @Test func resetClearsHistory() {
        let c = LearnerClock(); let l = Learner(file: file(), now: c.now)
        l.record(key: "k|", signal: .important); l.reset()
        #expect(l.eventCount == 0 && l.examples(limit: 5).isEmpty)
    }
    @Test func appOnlyFallbackAtHalfStrengthAndFilePermissions() throws {
        let f = file(); let c = LearnerClock(); let l = Learner(file: f, now: c.now)
        for _ in 0..<5 { l.record(key: "slack|", signal: .important) }   // app score 5 -> half = 2.5
        #expect(l.bias(for: "slack|bob") == 1)
        #expect(l.bias(for: "mail|bob") == 0)
        let attrs = try FileManager.default.attributesOfItem(atPath: f.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func saveTightensAnExistingFolderAndLeavesNoTempFiles() throws {
        let f = file(); let dir = f.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let l = Learner(file: f)
        l.record(key: "mail|", signal: .important)
        l.record(key: "mail|", signal: .dismissed)
        let dirMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        let fileMode = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
        #expect(dirMode == 0o700 && fileMode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["feedback.json"])
        #expect(Learner(file: f).eventCount == 2 && l.lastProblem == nil)
    }
}
