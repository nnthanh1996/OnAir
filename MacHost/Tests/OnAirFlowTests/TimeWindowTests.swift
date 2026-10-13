import Foundation
import Testing
@testable import OnAirFlow

struct TimeWindowTests {
    /// 1970-01-05 is a Monday. `day` 0 = Mon … 6 = Sun. UTC.
    func at(day: Int, hour: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval((4 + day) * 86_400 + hour * 3600))
    }

    func calendar(firstWeekday: Int = 1, zone: String = "UTC") -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        c.firstWeekday = firstWeekday
        return c
    }

    func node(from: Int? = nil, to: Int? = nil, days: [String]? = nil) -> Node {
        var p: [String: Param] = [:]
        if let from { p["from"] = .int(from) }
        if let to { p["to"] = .int(to) }
        if let days { p["days"] = .list(days) }
        return Node(kind: "cond.time", params: p)
    }

    func matches(_ n: Node, day: Int, hour: Int, calendar c: Calendar? = nil) -> Bool {
        TimeWindow(n)?.matches(at(day: day, hour: hour), calendar: c ?? calendar()) ?? false
    }

    let weekdays = ["mon", "tue", "wed", "thu", "fri"]

    // 1. Legacy from/to
    @Test func legacyHoursOnlyBehaveAsBefore() {
        let day = node(from: 9, to: 18)
        #expect(matches(day, day: 2, hour: 9))
        #expect(matches(day, day: 2, hour: 17))
        #expect(!matches(day, day: 2, hour: 18))
        #expect(!matches(day, day: 2, hour: 8))
        let night = node(from: 22, to: 7)
        #expect(matches(night, day: 5, hour: 23))
        #expect(matches(night, day: 5, hour: 6))
        #expect(!matches(night, day: 5, hour: 7))
        #expect(!matches(night, day: 5, hour: 12))
    }

    // 2. days only
    @Test func daysOnlyMatchesWholeListedDays() {
        let n = node(days: ["sat", "sun"])
        #expect(matches(n, day: 5, hour: 0))
        #expect(matches(n, day: 6, hour: 23))
        #expect(!matches(n, day: 0, hour: 12))
        #expect(!matches(n, day: 4, hour: 23))
    }

    // 3. Crossing-midnight day ownership
    @Test func aWindowCrossingMidnightBelongsToTheDayItStartsOn() {
        let n = node(from: 22, to: 6, days: weekdays)
        #expect(matches(n, day: 4, hour: 23))   // Fri 23:00
        #expect(matches(n, day: 5, hour: 2))    // Sat 02:00 (Friday's window)
        #expect(!matches(n, day: 5, hour: 23))  // Sat 23:00
        #expect(!matches(n, day: 0, hour: 2))   // Mon 02:00 (Sunday's window)
        #expect(matches(n, day: 1, hour: 2))    // Tue 02:00 (Monday's window)
        #expect(!matches(n, day: 2, hour: 12))  // outside the hours
    }

    @Test func aWindowEndingAtMidnightIsJustItsLastHour() {
        let n = node(from: 23, to: 0)
        #expect(matches(n, day: 1, hour: 23))
        #expect(!matches(n, day: 1, hour: 0))
        #expect(!matches(n, day: 1, hour: 22))
    }

    // 4. Rejections
    @Test func invalidShapesDoNotParseAndAreReportedByTheValidator() {
        #expect(TimeWindow(node(from: 9)) == nil)
        #expect(TimeWindow(node(to: 9)) == nil)
        #expect(TimeWindow(node(from: 9, to: 9)) == nil)
        #expect(TimeWindow(node(days: ["mon", "xyz"])) == nil)
        #expect(TimeWindow(node(days: ["mon", "mon"])) == nil)
        #expect(TimeWindow(node(days: [])) == nil)
        #expect(TimeWindow(node(days: ["Mon"])) == nil)   // stored names are lowercase only

        func issues(_ params: [String: Param]) -> (id: UUID, all: [FlowIssue]) {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add("cond.time", params)
            b.link(t, to: c)
            return (c, FlowValidator.validate(b.flow(scope: .feed), catalog: .v1).issues)
        }
        func has(_ params: [String: Param], _ issue: (UUID) -> FlowIssue) -> Bool {
            let r = issues(params)
            return r.all.contains(issue(r.id))
        }
        #expect(has(node(from: 9).params) { .missingParam(node: $0, name: "to") })
        #expect(has(node(to: 9).params) { .missingParam(node: $0, name: "from") })
        #expect(has(node(from: 9, to: 9).params) { .badParam(node: $0, name: "to") })
        #expect(has(node(days: ["mon", "xyz"]).params) { .badParam(node: $0, name: "days") })
        #expect(has(node(days: ["mon", "mon"]).params) { .badParam(node: $0, name: "days") })
        #expect(has(node(days: []).params) { .badParam(node: $0, name: "days") })
        #expect(has(node(days: ["Mon"]).params) { .badParam(node: $0, name: "days") })
    }

    @Test func aFreshBlockWithNoSettingsIsValidAndAlwaysMatches() {
        let n = node()
        #expect(TimeWindow(n) != nil)
        #expect(matches(n, day: 3, hour: 3))
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time")
        b.link(t, to: c)
        #expect(FlowValidator.validate(b.flow(scope: .feed), catalog: .v1).issues.isEmpty)
    }

    // 6. firstWeekday independence + the Mac's own calendar
    @Test func weekdayNamesIgnoreTheCalendarsFirstWeekday() {
        let n = node(days: ["mon"])
        for first in 1...7 {
            #expect(matches(n, day: 0, hour: 12, calendar: calendar(firstWeekday: first)))
            #expect(!matches(n, day: 6, hour: 12, calendar: calendar(firstWeekday: first)))
        }
    }

    @Test func theDayIsReadInTheCalendarsTimeZone() {
        // UTC Monday 20:00 is already Tuesday 09:00 in Auckland (UTC+13 in January).
        let n = node(from: 8, to: 10, days: ["tue"])
        #expect(matches(n, day: 0, hour: 20, calendar: calendar(zone: "Pacific/Auckland")))
        #expect(!matches(n, day: 0, hour: 20))
    }

    // Engine
    @Test func theEngineRoutesYesAndNoThroughTheWindow() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time", ["from": .int(9), "to": .int(18), "days": .list(weekdays)])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let flow = b.flow(scope: .feed)
        let engine = Engine(calendar: calendar())
        func run(day: Int, hour: Int) -> Bool {
            engine.run(flow, event: FlowEvent(scope: .feed, source: "macApp", date: at(day: day, hour: hour)), state: nil).matched
        }
        #expect(run(day: 1, hour: 10))
        #expect(!run(day: 5, hour: 10))
        #expect(!run(day: 1, hour: 20))
    }
}
