import Foundation
import OnAirKit
import Testing
@testable import HostCore

struct MainWindowRulesTests {
    let roles: [String: DeviceRole] = ["w": .watch, "p": .phone, "w2": .watch]

    func chip(_ connected: [String: LinkKind]) -> String {
        ConnectionSummary.chip(connected: connected, role: { roles[$0] })
    }

    @Test func chipNamesTheConnectedRoles() {
        #expect(chip([:]) == "Nothing connected")
        #expect(chip(["w": .wifi]) == "Watch connected")
        #expect(chip(["w": .wifi, "w2": .bluetooth]) == "Watch connected")
        #expect(chip(["p": .bluetooth]) == "iPhone connected")
        #expect(chip(["p": .wifi, "w": .bluetooth]) == "iPhone and Watch connected")
    }

    func menuLine(_ paired: [DeviceRole], _ connected: [String: LinkKind]) -> String {
        ConnectionSummary.menuLine(paired: paired, connected: connected, role: { roles[$0] })
    }

    @Test func menuLineNamesTheRoles() {
        #expect(menuLine([], [:]) == "No device paired")
        // Watches only: the wording from before iPhones could pair.
        #expect(menuLine([.watch], [:]) == "1 watch paired, not connected")
        #expect(menuLine([.watch, .watch], [:]) == "2 watches paired, none connected")
        #expect(menuLine([.watch, .watch], ["w": .wifi]) == "1 watch connected")
        #expect(menuLine([.watch, .watch], ["w": .wifi, "w2": .bluetooth]) == "2 watches connected")
        // A lone iPhone is not a watch.
        #expect(menuLine([.phone], [:]) == "1 iPhone paired, not connected")
        #expect(menuLine([.phone], ["p": .wifi]) == "1 iPhone connected")
        // Both kinds.
        #expect(menuLine([.watch, .phone], [:]) == "2 devices paired, none connected")
        #expect(menuLine([.watch, .phone], ["p": .wifi]) == "1 iPhone connected")
        #expect(menuLine([.watch, .phone], ["w": .wifi, "p": .wifi]) == "2 devices connected")
        #expect(menuLine([.watch], ["gone": .wifi]) == "1 watch paired, not connected")
    }

    @Test func chipIgnoresUnknownDevices() {
        #expect(chip(["gone": .wifi]) == "Nothing connected")
    }

    @Test func lastSeenMovesOnConnectLinkChangeAndDrop() {
        let t0 = Date(timeIntervalSince1970: 0), t1 = Date(timeIntervalSince1970: 100)
        var seen = ConnectionSummary.updatedLastSeen([:], before: [:], after: ["w": .wifi], now: t0)
        #expect(seen == ["w": t0])
        // Unchanged devices keep their time; a new one gets now.
        seen = ConnectionSummary.updatedLastSeen(seen, before: ["w": .wifi], after: ["w": .wifi, "p": .wifi], now: t1)
        #expect(seen == ["w": t0, "p": t1])
        // A link change and a drop both count.
        let t2 = Date(timeIntervalSince1970: 200)
        seen = ConnectionSummary.updatedLastSeen(seen, before: ["w": .wifi, "p": .wifi], after: ["w": .bluetooth], now: t2)
        #expect(seen == ["w": t2, "p": t2])
    }

    @Test func commandCommaSelectsPreferences() {
        #expect(MainWindowPane.forKeyEquivalent(",") == .preferences)
        #expect(MainWindowPane.forKeyEquivalent("x") == nil)
        #expect(MainWindowPane.allCases == [.approvals, .devices, .activity, .rules, .preferences])
        #expect(MainWindowPane.allCases.filter { $0.keyEquivalent != nil } == [.preferences])
    }

    @Test func rulesPaneHasATitleAndSymbol() {
        #expect(MainWindowPane.rules.title == "Rules")
        #expect(MainWindowPane.rules.symbol == "point.3.connected.trianglepath.dotted")
        #expect(MainWindowPane.rules.keyEquivalent == nil)
    }

    @Test func activationPolicy() {
        #expect(WindowPolicyRules.atLaunch(keepInMenuBar: true) == .accessory)
        #expect(WindowPolicyRules.atLaunch(keepInMenuBar: false) == nil)
        #expect(WindowPolicyRules.whileWindowOpen == .regular)
        #expect(WindowPolicyRules.afterClose(keepInMenuBar: true) == .accessory)
        #expect(WindowPolicyRules.afterClose(keepInMenuBar: false) == .terminate)
    }
}

struct MainWindowLifecycleTests {
    private func run(_ events: [MainWindowLifecycle.Event]) -> [Bool] {
        var lifecycle = MainWindowLifecycle()
        return events.map { lifecycle.handle($0) }
    }

    @Test func startsClosed() {
        #expect(!MainWindowLifecycle().isOpen)
    }

    @Test func repeatedShowsCountOnce() {
        #expect(run([.shown, .shown, .shown]) == [true, false, false])
    }

    @Test func closeBeforeAnyShowIsIgnored() {
        #expect(run([.closed, .shown]) == [false, true])
    }

    @Test func everyOpenCloseCycleFiresOnceEach() {
        #expect(run([.shown, .shown, .closed, .closed, .shown, .closed])
            == [true, false, true, false, true, true])
    }
}
