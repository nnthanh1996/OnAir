import Foundation
import Testing
@testable import OnAirFlow

@Suite struct PresenceConditionTests {
    /// trigger → cond (yes → mute). `matched` is true only when the condition took `yes`.
    private func matches(_ kind: String, _ params: [String: Param], mac: MacPresence? = nil,
                         watch: Bool? = nil) -> Bool {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let event = FlowEvent(scope: .feed, source: "macApp", mac: mac, watchConnected: watch)
        return Engine().run(b.flow(scope: .feed), event: event, state: nil).matched
    }

    private func mac(_ state: String, minutes: Int? = nil, _ presence: MacPresence?) -> Bool {
        var p: [String: Param] = ["state": .choice(state)]
        if let minutes { p["minutes"] = .int(minutes) }
        return matches("cond.mac", p, mac: presence)
    }

    @Test func lockedMatchesOnlyALockedMac() {
        #expect(mac("locked", .locked))
        #expect(!mac("locked", .active(idleSeconds: 0)))
        #expect(!mac("locked", .active(idleSeconds: 9_999)))
    }

    @Test func idleAndActiveSplitAtMinutesTimesSixty() {
        // default 5 minutes: 300 s is the first idle second
        for (seconds, idle) in [(0.0, false), (299.0, false), (300.0, true), (301.0, true)] {
            #expect(mac("idle", .active(idleSeconds: seconds)) == idle, "idle at \(seconds)")
            #expect(mac("active", .active(idleSeconds: seconds)) == !idle, "active at \(seconds)")
        }
        // explicit minutes, including the top of the range
        #expect(mac("idle", minutes: 10, .active(idleSeconds: 599)) == false)
        #expect(mac("idle", minutes: 10, .active(idleSeconds: 600)))
        #expect(mac("idle", minutes: 120, .active(idleSeconds: 7_200)))
        #expect(mac("active", minutes: 120, .active(idleSeconds: 7_199)))
    }

    @Test func aLockedMacIsNeitherIdleNorActive() {
        #expect(!mac("idle", .locked))
        #expect(!mac("active", .locked))
    }

    @Test func unknownMacTakesNoForEveryState() {
        for state in ["active", "idle", "locked"] { #expect(!mac(state, nil), Comment(rawValue: state)) }
    }

    @Test func watchConnectedAndAwayAgainstTrueFalseAndUnknown() {
        func watch(_ state: String, _ connected: Bool?) -> Bool {
            matches("cond.watch", ["state": .choice(state)], watch: connected)
        }
        #expect(watch("connected", true))
        #expect(!watch("connected", false))
        #expect(watch("away", false))
        #expect(!watch("away", true))
        #expect(!watch("connected", nil))
        #expect(!watch("away", nil))   // unknown is not "away"
    }

    @Test func eventsWithoutTheNewFieldsBehaveAsBefore() {
        let e = FlowEvent(scope: .feed, source: "macApp")
        #expect(e.mac == nil)
        #expect(e.watchConnected == nil)
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.source", ["source": .choice("macApp")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        #expect(Engine().run(b.flow(scope: .feed), event: e, state: nil).matched)
    }

    // MARK: validation

    private func issues(_ kind: String, _ params: [String: Param]) -> ([FlowIssue], UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let m = b.add("action.mute"), p = b.add("action.pin")
        b.link(t, to: c); b.link(c, "yes", to: m); b.link(c, "no", to: p)
        return (FlowValidator.validate(b.flow(scope: .feed)).issues, c)
    }

    @Test func minutesAbsentIsValidAndMeansFive() throws {
        let (found, _) = issues("cond.mac", ["state": .choice("idle")])
        #expect(found.isEmpty)
        let node = Node(kind: "cond.mac", params: ["state": .choice("idle")])
        #expect(try #require(MacCondition(node)).minutes == 5)
    }

    @Test func badMinutesBadStateAndMissingStateAreInvalid() {
        let (low, c1) = issues("cond.mac", ["state": .choice("idle"), "minutes": .int(0)])
        #expect(low.contains(.badParam(node: c1, name: "minutes")))
        let (high, c2) = issues("cond.mac", ["state": .choice("idle"), "minutes": .int(121)])
        #expect(high.contains(.badParam(node: c2, name: "minutes")))
        let (unknown, c3) = issues("cond.mac", ["state": .choice("asleep")])
        #expect(unknown.contains(.badParam(node: c3, name: "state")))
        let (missing, c4) = issues("cond.mac", [:])
        #expect(missing.contains(.missingParam(node: c4, name: "state")))
        let (watch, c5) = issues("cond.watch", ["state": .choice("idle")])
        #expect(watch.contains(.badParam(node: c5, name: "state")))
    }

    @Test func invalidConditionNodesNeverMatch() {
        #expect(MacCondition(Node(kind: "cond.mac", params: ["state": .choice("idle"), "minutes": .int(0)])) == nil)
        #expect(MacCondition(Node(kind: "cond.mac", params: [:])) == nil)
        #expect(WatchCondition(Node(kind: "cond.watch", params: ["state": .choice("nope")])) == nil)
    }
}
