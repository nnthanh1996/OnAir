import Foundation
import Testing
@testable import HostCore

@MainActor
struct FlowStateStoreTests {
    @Test func setsAndReadsAnEntryAcrossARestart() {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        let (flow, node) = (UUID(), UUID())
        FlowStateStore(url: url).set(flow: flow, node: node, for: "prompt:ABC")
        let again = FlowStateStore(url: url)
        #expect(again.entry(for: "prompt:ABC")?.flow == flow)
        #expect(again.entry(for: "prompt:ABC")?.node == node)
        #expect(again.entry(for: "prompt:OTHER") == nil)
    }

    @Test func clearRemovesTheEntry() {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        let store = FlowStateStore(url: url)
        store.set(flow: UUID(), node: UUID(), for: "x")
        store.clear("x")
        #expect(store.entry(for: "x") == nil)
    }

    @Test func theFileNeverContainsTheItemID() throws {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        FlowStateStore(url: url).set(flow: UUID(), node: UUID(), for: "prompt:SECRET-ITEM-ID-123")
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(!text.contains("SECRET-ITEM-ID-123"))
        #expect(!text.contains("prompt:"))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func oldEntriesArePurgedOnLoad() {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let writer = FlowStateStore(url: url, maxAge: 100, now: { t0 })
        writer.set(flow: UUID(), node: UUID(), for: "old")
        let fresh = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(50) })
        #expect(fresh.entry(for: "old") != nil)
        let reader = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(101) })
        #expect(reader.entry(for: "old") == nil)
    }

    @Test func aDamagedFileStartsEmpty() throws {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: url)
        let store = FlowStateStore(url: url)
        #expect(store.entry(for: "x") == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(FileManager.default.fileExists(atPath: url.path + ".corrupt"))
        store.set(flow: UUID(), node: UUID(), for: "x")
        #expect(store.entry(for: "x") != nil)
    }

    @Test func aMissingFileIsNotQuarantined() throws {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        _ = FlowStateStore(url: url)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".corrupt"))
    }

    @Test func thePurgeOnLoadIsPersisted() throws {
        let url = flowTestURL("flow-state.json")
        defer { removeFlowTestDir(url) }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        FlowStateStore(url: url, maxAge: 100, now: { t0 }).set(flow: UUID(), node: UUID(), for: "old")
        let before = try Data(contentsOf: url)
        _ = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(101) })
        #expect(try Data(contentsOf: url) != before)
        // Even a reader that thinks it is still fresh no longer finds the entry.
        let early = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(50) })
        #expect(early.entry(for: "old") == nil)
    }
}
