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
        #expect(MainWindowPane.allCases == [.approvals, .devices, .activity, .preferences])
        #expect(MainWindowPane.allCases.filter { $0.keyEquivalent != nil } == [.preferences])
    }

    @Test func activationPolicy() {
        #expect(WindowPolicyRules.atLaunch(keepInMenuBar: true) == .accessory)
        #expect(WindowPolicyRules.atLaunch(keepInMenuBar: false) == nil)
        #expect(WindowPolicyRules.whileWindowOpen == .regular)
        #expect(WindowPolicyRules.afterClose(keepInMenuBar: true) == .accessory)
        #expect(WindowPolicyRules.afterClose(keepInMenuBar: false) == .terminate)
    }
}
