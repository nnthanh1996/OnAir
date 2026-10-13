import Foundation
import OnAirFlow
import Testing
@testable import HostCore

/// A settable clock for the history and timer tests.
final class FlowClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ s: TimeInterval) { now.addTimeInterval(s) }
}

@MainActor
struct FlowHistoryTests {
    @Test func counterWindowAndTrim() {
        let clock = FlowClock()
        let counter = RepeatCounter(now: { clock.now })
        let event = FlowEvent(scope: .feed, source: "macApp", app: "Mail", sender: "Ann")
        counter.record(event); clock.advance(300); counter.record(event)
        #expect(counter.count(by: "app", event: event, within: 600) == 2)
        #expect(counter.count(by: "app", event: event, within: 200) == 1)
        #expect(counter.count(by: "sender", event: event, within: 600) == 2)
        clock.advance(25 * 3600)
        counter.record(event) // trims everything older than 24 h
        #expect(counter.count(by: "app", event: event, within: 86_400 * 2) == 1)
    }

    @Test func feedRepeatsDoNotCountForApprovals() {
        let counter = RepeatCounter()
        let feed = FlowEvent(scope: .feed, source: "macApp", app: "Terminal")
        let approval = FlowEvent(scope: .approval, source: "macApp", app: "Terminal")
        counter.record(feed); counter.record(feed)
        #expect(counter.count(by: "app", event: approval, within: 600) == 0)
        counter.record(approval)
        #expect(counter.count(by: "app", event: approval, within: 600) == 1)
        #expect(counter.count(by: "app", event: feed, within: 600) == 2)
    }

    @Test func counterNeverMatchesMissingKey() {
        let counter = RepeatCounter()
        let approval = FlowEvent(scope: .approval, source: "terminal")
        counter.record(approval)
        #expect(counter.count(by: "sender", event: approval, within: 600) == 0)
        #expect(counter.count(by: "app", event: approval, within: 600) == 0)
    }

    @Test func answerKeyNormalizesCommand() {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        let memory = AnswerMemory(url: url)
        memory.remember(app: "Terminal", command: "rm -rf /tmp/x", answer: "allow", ttl: 600)
        #expect(memory.answer(app: "Terminal", command: "  RM   -rf  /tmp/x ", within: 600) == "allow")
        #expect(memory.answer(app: "terminal", command: "rm -rf /tmp/x", within: 600) == "allow")
        #expect(memory.answer(app: "Mail", command: "rm -rf /tmp/x", within: 600) == nil)
    }

    @Test func answerExpiresAndHonoursWindow() {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        let clock = FlowClock()
        let memory = AnswerMemory(url: url, now: { clock.now })
        memory.remember(app: "T", command: "ls", answer: "deny", ttl: 600)
        clock.advance(300)
        #expect(memory.answer(app: "T", command: "ls", within: 600) == "deny")
        #expect(memory.answer(app: "T", command: "ls", within: 200) == nil) // older than the condition's window
        clock.advance(400) // past the ttl
        #expect(memory.answer(app: "T", command: "ls", within: 7200) == nil)
    }

    @Test func ttlIsCappedAtMaxAge() {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        let clock = FlowClock()
        let memory = AnswerMemory(url: url, maxAge: 600, now: { clock.now })
        memory.remember(app: "T", command: "ls", answer: "allow", ttl: 86_400)
        clock.advance(601)
        #expect(memory.answer(app: "T", command: "ls", within: 86_400) == nil)
    }

    @Test func onlyAllowOrDenyIsRemembered() {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        let memory = AnswerMemory(url: url)
        memory.remember(app: "T", command: "ls", answer: "maybe", ttl: 600)
        #expect(memory.answer(app: "T", command: "ls", within: 600) == nil)
    }

    @Test func noRawCommandOnDisk() throws {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        AnswerMemory(url: url).remember(app: "SecretApp", command: "curl https://secret.example/token", answer: "allow", ttl: 600)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(!text.contains("secret.example"))
        #expect(!text.contains("SecretApp"))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // A fresh instance reads it back.
        #expect(AnswerMemory(url: url).answer(app: "SecretApp", command: "curl https://secret.example/token", within: 600) == "allow")
    }

    @Test func corruptFileIsSetAside() throws {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let memory = AnswerMemory(url: url)
        #expect(memory.answer(app: "T", command: "ls", within: 600) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".corrupt"))
    }

    @Test func hostHistoryReadsBothStores() {
        let url = flowTestURL("answers.json")
        defer { removeFlowTestDir(url) }
        let counter = RepeatCounter()
        let memory = AnswerMemory(url: url)
        let history = HostFlowHistory(counter: counter, memory: memory)
        let event = FlowEvent(scope: .approval, source: "terminal", app: "Terminal", command: "ls -la")
        counter.record(event)
        memory.remember(app: "Terminal", command: "ls -la", answer: "allow", ttl: 600)
        #expect(history.repeats(by: "app", event: event, within: 600) == 1)
        #expect(history.answer(for: event, within: 600) == "allow")
        var noCommand = event
        noCommand.command = nil
        #expect(history.answer(for: noCommand, within: 600) == nil)
    }
}
