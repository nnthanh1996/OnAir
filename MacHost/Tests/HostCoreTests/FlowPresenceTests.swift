import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

struct FakeProbe: MacPresenceProbe {
    var locked: Bool?
    var idle: Double = 0
    func isScreenLocked() -> Bool? { locked }
    func idleSeconds() -> Double { idle }
}

struct MacPresenceReaderTests {
    @Test func lockedSessionReadsAsLocked() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: true, idle: 900)).read() == .locked)
    }

    @Test func unlockedSessionCarriesTheIdleSeconds() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: false, idle: 42.5)).read() == .active(idleSeconds: 42.5))
    }

    @Test func anUnavailableSessionIsUnknownNotActive() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: nil, idle: 0)).read() == nil)
    }

    @Test func theSystemProbeAnswersWithoutCrashing() {
        // Real CoreGraphics: the values depend on the machine, only the shape is pinned.
        let probe = SystemMacPresenceProbe()
        #expect(probe.idleSeconds() >= 0)
        _ = probe.isScreenLocked()
    }
}

struct WatchOnlineTests {
    private func device(_ id: String, _ role: DeviceRole) -> Device {
        Device(keyId: id, name: id, publicKey: Data(), apnsToken: nil, pairedAt: .now, role: role)
    }

    @Test func onlyAConnectedWatchCounts() {
        let devices = [device("w", .watch), device("p", .phone)]
        #expect(FlowPresence.watchOnline(devices: devices, isConnected: { $0 == "w" }))
        #expect(!FlowPresence.watchOnline(devices: devices, isConnected: { $0 == "p" }))   // a phone is not a watch
        #expect(!FlowPresence.watchOnline(devices: devices, isConnected: { _ in false }))
        #expect(!FlowPresence.watchOnline(devices: [], isConnected: { _ in true }))
    }
}

@MainActor
struct FlowRunnerPresenceTests {
    private func runner(_ flows: [Flow]) throws -> (FlowRunner, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        let states = FlowStateStore(url: url.deletingLastPathComponent().appending(path: "flow-state.json"))
        return (FlowRunner(store: store, states: states), url)
    }

    /// Locked Mac → deny; anything else (including unknown) → ask on the watch.
    private func lockedDenies() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let d = b.add("action.autoDeny"), k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: d); b.link(c, "no", to: k)
        return b.flow(scope: .approval, name: "Locked denies")
    }

    private let event = FlowEvent(scope: .approval, source: "terminal", risk: "low")

    @Test func decideFillsTheEventFromThePresenceProvider() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked, watchConnected: false) }
        #expect(r.decide(event, itemID: "i")?.outcome.actions.map(\.kind) == ["action.autoDeny"])
    }

    @Test func withoutAProviderTheStateIsUnknownAndTakesNo() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        #expect(r.presence == nil)
        #expect(r.decide(event, itemID: "i")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        r.presence = { FlowPresence(mac: nil, watchConnected: nil) }
        #expect(r.decide(event, itemID: "j")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func aValueTheCallerAlreadySetIsNotOverwritten() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked) }
        var e = event
        e.mac = .active(idleSeconds: 0)
        #expect(r.decide(e, itemID: "i")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func theFilledValuesNeverReachOnEntered() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let s = b.add(KindID.state, ["name": .string("Away")])
        b.link(t, to: c); b.link(c, "yes", to: s)
        let (r, url) = try runner([b.flow(scope: .approval)]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked, watchConnected: true) }
        var seen: [FlowEvent] = []
        r.onEntered = { _, _, e in seen.append(e) }
        #expect(r.decide(event, itemID: "i")?.enteredState != nil)
        #expect(seen.count == 1)
        #expect(seen[0].mac == nil)
        #expect(seen[0].watchConnected == nil)
    }

    @Test func advanceReadsThePresenceAtTimeoutToo() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Waiting"), "after": .duration(60)])
        let c = b.add("cond.watch", ["state": .choice("away")])
        let d = b.add("action.autoDeny")
        b.link(t, to: s); b.link(s, "timeout", to: c); b.link(c, "yes", to: d)
        let flow = b.flow(scope: .approval)
        let (r, url) = try runner([flow]); defer { removeFlowTestDir(url) }
        r.states.set(flow: flow.id, node: s, for: "p1")
        r.presence = { FlowPresence(watchConnected: false) }
        #expect(r.advance(itemID: "p1", event: event, elapsed: 61)?.outcome.actions.map(\.kind) == ["action.autoDeny"])
        r.states.set(flow: flow.id, node: s, for: "p2")
        r.presence = { FlowPresence(watchConnected: true) }
        #expect(r.advance(itemID: "p2", event: event, elapsed: 61) == nil)
    }
}
