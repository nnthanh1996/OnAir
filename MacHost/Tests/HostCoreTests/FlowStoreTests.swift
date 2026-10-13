import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowStoreTests {
    @Test func missingFileMeansNoFlows() {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem == nil)
    }

    @Test func savedFlowsSurviveARestartAsDrafts() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        var flow = FlowBuilder.quietApprovals()
        flow.status = .enabled // a caller may not smuggle one in
        try store.save(flow)
        #expect(store.flows.first?.status == .draft)
        let again = FlowStore(url: url)
        #expect(again.flows.count == 1)
        #expect(again.flows.first?.id == flow.id)
        #expect(again.flows.first?.nodes == flow.nodes)
    }

    @Test func theFileIsPrivate() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        try FlowStore(url: url).save(FlowBuilder.muteAll())
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func enablingChecksValidityAndRiskConfirmation() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let quiet = FlowBuilder.quietApprovals()
        try store.save(quiet)
        #expect(throws: FlowStore.EnableError.needsConfirmation(risky: [quiet.nodes[2].id])) {
            try store.enable(quiet.id, confirmingRisk: false)
        }
        #expect(store.flows.first?.status == .draft)
        try store.enable(quiet.id, confirmingRisk: true)
        #expect(store.flows.first?.status == .enabled)

        var broken = FlowBuilder()
        broken.add("hologram.beam")
        let bad = broken.flow(scope: .approval, name: "Broken")
        try store.save(bad)
        #expect(throws: FlowStore.EnableError.self) { try store.enable(bad.id, confirmingRisk: true) }
        #expect(throws: FlowStore.EnableError.unknown) { try store.enable(UUID(), confirmingRisk: true) }
    }

    @Test func aSafeFlowEnablesWithoutConfirmation() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let mute = FlowBuilder.muteAll()
        try store.save(mute)
        try store.enable(mute.id, confirmingRisk: false)
        #expect(store.enabled(.feed).map(\.id) == [mute.id])
    }

    @Test func editingAnEnabledFlowReturnsItToDraft() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        var mute = FlowBuilder.muteAll()
        try store.save(mute)
        try store.enable(mute.id, confirmingRisk: false)
        mute.name = "Renamed"
        try store.save(mute)
        #expect(store.flows.first?.status == .draft)
        #expect(store.enabled(.feed).isEmpty)
    }

    @Test func enabledFlowsComeBackInPriorityOrderPerScope() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let late = FlowBuilder.muteAll(name: "B", priority: 5)
        let early = FlowBuilder.muteAll(name: "A", priority: 1)
        let approval = FlowBuilder.quietApprovals()
        for f in [late, early, approval] { try store.save(f) }
        try store.enable(late.id, confirmingRisk: false)
        try store.enable(early.id, confirmingRisk: false)
        try store.enable(approval.id, confirmingRisk: true)
        #expect(store.enabled(.feed).map(\.name) == ["A", "B"])
        #expect(store.enabled(.approval).map(\.id) == [approval.id])
        try store.disable(early.id)
        #expect(store.enabled(.feed).map(\.name) == ["B"])
    }

    @Test func deleteRemovesTheFlowFromDisk() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let f = FlowBuilder.muteAll()
        try store.save(f)
        try store.delete(f.id)
        #expect(FlowStore(url: url).flows.isEmpty)
    }

    @Test func aCorruptFileIsSetAsideAndTheHostStartsEmpty() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".corrupt"))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileFromANewerOnAirIsKeptNotOverwritten() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":99,"flows":[{"future":true}]}"#.utf8).write(to: url)
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".unsupported"))
    }

    @Test func aFileWithAnUnknownNodeKindStillLoadsAndCannotBeEnabled() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        var b = FlowBuilder()
        b.add("trigger.approval"); b.add("future.kind")
        let f = b.flow(scope: .approval)
        try store.save(f)
        let again = FlowStore(url: url)
        #expect(again.flows.count == 1)
        #expect(throws: FlowStore.EnableError.self) { try again.enable(f.id, confirmingRisk: true) }
    }

    @Test func anUnknownScopeIsTreatedAsCorrupt() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let f = FlowBuilder.muteAll()
        let good = try JSONEncoder().encode(FileShapeProbe(schemaVersion: 1, flows: [f]))
        let bad = String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"feed\"", with: "\"hologram\"")
        try Data(bad.utf8).write(to: url)
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".corrupt"))
    }

    @Test func anUnreadableFileBlocksSavesAndIsLeftUntouched() throws {
        let url = flowTestURL()
        defer { removeFlowTestDir(url) }
        let first = FlowStore(url: url)
        try first.save(FlowBuilder.muteAll())
        let before = try Data(contentsOf: url)
        // chmod 000 makes the file unreadable (and Data(contentsOf:) fails) without moving it.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(throws: (any Error).self) { try store.save(FlowBuilder.muteAll()) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func setPrioritiesNumbersFlowsInTheGivenOrder() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A", priority: 5), b = FlowBuilder.muteAll(name: "B", priority: 5)
        try store.save(a); try store.save(b)
        try store.enable(a.id, confirmingRisk: false); try store.enable(b.id, confirmingRisk: false)

        try store.setPriorities([b.id, a.id])

        #expect(store.enabled(.feed).map(\.name) == ["B", "A"])
        #expect(store.flows.first { $0.id == b.id }?.priority == 0)
        #expect(store.flows.first { $0.id == a.id }?.priority == 1)
    }

    @Test func setPrioritiesKeepsStatusIgnoresUnknownIdsAndTouchesOnlyListedFlows() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A"), other = FlowBuilder.quietApprovals(name: "Other", priority: 9)
        try store.save(a); try store.save(other)
        try store.enable(a.id, confirmingRisk: false)

        try store.setPriorities([UUID(), a.id])

        #expect(store.flows.first { $0.id == a.id }?.status == .enabled)
        #expect(store.flows.first { $0.id == a.id }?.priority == 1)
        #expect(store.flows.first { $0.id == other.id }?.priority == 9)
    }

    @Test func setPrioritiesSurvivesAReload() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A"), b = FlowBuilder.muteAll(name: "B")
        try store.save(a); try store.save(b)
        try store.setPriorities([b.id, a.id])

        let reloaded = FlowStore(url: url)
        #expect(reloaded.flows.first { $0.id == b.id }?.priority == 0)
        #expect(reloaded.flows.first { $0.id == a.id }?.priority == 1)
    }
}

private struct FileShapeProbe: Codable { var schemaVersion: Int; var flows: [Flow] }
