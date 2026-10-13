# Rule Flows Round 2: Weekdays on the Time Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extend the existing `cond.time` ("Time window") condition so a rule can match on day of week as well as hour, with a glass day-chip editor and a "Pretend it's…" dry-run date.

**Architecture:** No new node kind. `cond.time` gains an optional `days` list and its `from`/`to` hours become optional. All matching, validation-of-meaning and captioning live in one pure value type, `TimeWindow` (in `OnAirFlow`), which the engine, validator, presentation and editor all read. Day-name validity is enforced by `ParamSpec.accepts` (a list with `choices` must hold only those choices, once each), so the validator, FlowSpec authoring and the editor share one rule.

**Tech Stack:** Swift 6.2, SwiftPM, Swift Testing, SwiftUI glass, XcodeGen. Packages `OnAirFlow` (pure Foundation), `HostCore`, `OnAirHost`.

**Spec:** `docs/superpowers/specs/2026-10-13-rule-flows-round-2-design.md`

## Global Constraints

- Hours only; no minute precision, time zones other than the Mac's, holidays, new triggers or new actions.
- `cond.time` params: `from` int 0…23 optional, `to` int 0…23 optional, `days` list of `mon,tue,wed,thu,fri,sat,sun` optional.
- `from`/`to` are both set or both absent. Both absent = all day. `from == to` is invalid. A lone `from` or `to` stays invalid (`missingParam` for the missing one).
- Hours: `from < to` matches `from ≤ hour < to`; `from > to` crosses midnight and matches `hour ≥ from || hour < to`.
- A window that crosses midnight belongs to the day it starts on (days = Mon–Fri, 22–06: Fri 23:00 yes, Sat 02:00 yes, Sat 23:00 no, Mon 02:00 no).
- `days` absent = every day. An empty `days` list is invalid (`badParam`); the editor omits the param instead. Unknown or duplicate day names are `badParam`, never silently ignored.
- Weekday math uses the engine's injected `Calendar` and fixed `Calendar.Component.weekday` numbers (Sunday = 1), never `firstWeekday`.
- A stored flow with only `from` and `to` runs exactly as before. Nothing is migrated.
- `Catalog.newKindIDs` is unchanged.
- Captions: consecutive days collapse to a range, Sat+Sun reads "Weekends", Mon–Fri reads "Weekdays", seven days read "Every day", no hours reads "all day" (e.g. "Weekdays · 09:00–18:00", "Weekends · all day", "Every day · 22:00–07:00").
- Dry run only changes the sample event's `date`; history stays empty, the real clock and the stored rule are untouched.
- Authoring errors reuse `AuthoringFailure.badSetting`.
- Commits carry no attribution lines.
- Test command: `cd /Users/alannguyen/Documents/Alan's\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test` (baseline: 665 tests in 74 suites, passing).

## Review Focus

1. A freshly added Time window block now has no params. It is valid and matches always ("Every day · all day"). Before this round it started with `from == to` and showed an issue. This is intended; Task 1 pins it with a test and Task 2 pins its caption.
2. The weekday is read in the Mac's calendar at the event's own timestamp. Near midnight a UTC Monday can be a local Tuesday; Task 1 pins this with a non-UTC calendar.
3. A stored day name with the wrong case (`"Mon"`) is `badParam` in the validator (the editor and FlowSpec only ever write lowercase). Task 1 pins this.
4. A window ending at midnight (`23`→`0`) is valid and matches only the 23:00 hour; Task 1 pins it.
5. Changing the pretend date must not mark the rule dirty, change the stored rule, or survive as a saved setting. Task 4 pins it.

---

### Task 1: TimeWindow, catalog, validator, engine

**Files:**
- Create: `MacHost/Sources/OnAirFlow/TimeWindow.swift`
- Modify: `MacHost/Sources/OnAirFlow/Registry.swift` (`KindID.time`, `ParamSpec.accepts`)
- Modify: `MacHost/Sources/OnAirFlow/CatalogV1.swift:30-32` (cond.time params)
- Modify: `MacHost/Sources/OnAirFlow/Validator.swift` (`timeIssues`, called next to `behaviorIssues`)
- Modify: `MacHost/Sources/OnAirFlow/Engine.swift:161-164` (cond.time case)
- Modify: `MacHost/Tests/OnAirFlowTests/ValidatorTests.swift:39-44`, `CatalogTests.swift:10`, `PresentationTests.swift:52-54` only if they now fail (see Step 6)
- Create: `MacHost/Tests/OnAirFlowTests/TimeWindowTests.swift`

**Interfaces:**
- Consumes: `Node.int(_:)`, `Node.list(_:)`, `Node.params`, `Param.list([String])`, `FlowEvent(scope:source:…date:)` (`var date: Date`), `Engine(catalog:calendar:)`, `FlowBuilder` (test helper: `b.add(kind, params)`, `b.link(from, port, to:)`, `b.flow(scope:)`).
- Produces (later tasks rely on these exact names):
  - `KindID.time == "cond.time"`.
  - `public struct TimeWindow: Equatable` with
    - `public static let dayNames = ["mon","tue","wed","thu","fri","sat","sun"]`
    - `public init?(_ node: Node)`: nil when the node's time settings are invalid (lone hour, `from == to`, empty/unknown/duplicate days)
    - `public func matches(_ date: Date, calendar: Calendar) -> Bool`
    - `public var caption: String` (Task 2)
  - `ParamSpec.accepts`: a `.list` param with non-empty `choices` accepts only a non-empty list of distinct entries all in `choices`; a `.list` with no `choices` is unchanged.
  - Validator: `cond.time` emits `missingParam(node, "to")` / `"from"` for a lone hour, `badParam(node, "to")` for `from == to`, and `badParam(node, "days")` via `accepts`.

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/OnAirFlowTests/TimeWindowTests.swift`:

```swift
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
```

> `FlowEvent`'s initializer labels are used as in `Tests/OnAirFlowTests/EngineTests.swift`; if `matched` or `state:` differ from the engine's real `run` signature (`Sources/OnAirFlow/Engine.swift`), adapt only the call, never an assertion.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd MacHost && swift test --filter TimeWindowTests`
Expected: build FAIL (`cannot find 'TimeWindow' in scope`).

- [ ] **Step 3: Implement**

`MacHost/Sources/OnAirFlow/Registry.swift`: add to `KindID`:

```swift
    public static let time = "cond.time"
```

and replace the `.list` case of `ParamSpec.accepts`:

```swift
        case (.list, .list(let l)):
            // A list with `choices` (the Time window's days) holds each choice at most once.
            !l.isEmpty && (choices.isEmpty || (l.allSatisfy(choices.contains) && Set(l).count == l.count))
```

`MacHost/Sources/OnAirFlow/CatalogV1.swift` (the `cond.time` kind): replace its `params:` with

```swift
            params: [ParamSpec("from", .int, required: false, range: 0...23),
                     ParamSpec("to", .int, required: false, range: 0...23),
                     ParamSpec("days", .list, choices: TimeWindow.dayNames, required: false)],
```

(keep the kind's id, title, scopes and `ports: yesNo` exactly as they are).

Create `MacHost/Sources/OnAirFlow/TimeWindow.swift`:

```swift
import Foundation

/// What a Time window block means: optional days of the week and an optional range of hours.
/// Engine, validator, captions and the editor all read it, so the rules live here once.
public struct TimeWindow: Equatable, Sendable {
    public static let dayNames = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    struct Hours: Equatable, Sendable { let from: Int, to: Int }

    /// Indices into `dayNames` (Monday = 0). Nil = every day.
    let days: Set<Int>?
    /// Nil = all day.
    let hours: Hours?

    /// Nil when the node's time settings are not valid: one hour without the other, equal hours,
    /// or an empty, unknown or repeated day list.
    public init?(_ node: Node) {
        switch (node.int("from"), node.int("to")) {
        case (nil, nil): hours = nil
        case let (from?, to?):
            guard from != to else { return nil }
            hours = Hours(from: from, to: to)
        default: return nil
        }
        if let raw = node.params["days"] {
            guard case .list(let names) = raw, !names.isEmpty else { return nil }
            let indices = names.compactMap { Self.dayNames.firstIndex(of: $0) }
            guard indices.count == names.count, Set(indices).count == indices.count else { return nil }
            days = Set(indices)
        } else {
            days = nil
        }
    }

    /// A window that crosses midnight belongs to the day it starts on, so after midnight the
    /// previous day is the one that must be listed. The weekday comes from `calendar` at `date`
    /// using fixed weekday numbers (Sunday = 1), never `firstWeekday`.
    public func matches(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        var owner = (calendar.component(.weekday, from: date) + 5) % 7   // Mon = 0 … Sun = 6
        if let hours {
            if hours.from < hours.to {
                guard hours.from <= hour, hour < hours.to else { return false }
            } else if hour >= hours.from {
                // Evening part: today owns it.
            } else if hour < hours.to {
                owner = (owner + 6) % 7
            } else {
                return false
            }
        }
        return days?.contains(owner) ?? true
    }
}
```

`MacHost/Sources/OnAirFlow/Validator.swift`: next to the `behaviorIssues` call add

```swift
            if node.kind == KindID.time { issues += timeIssues(node) }
```

and next to `behaviorIssues` add

```swift
    /// The Time window rules `ParamSpec` cannot express: hours come as a pair and differ.
    private static func timeIssues(_ node: Node) -> [FlowIssue] {
        let hasFrom = node.params["from"] != nil, hasTo = node.params["to"] != nil
        if hasFrom != hasTo { return [.missingParam(node: node.id, name: hasFrom ? "to" : "from")] }
        if let from = node.int("from"), from == node.int("to") { return [.badParam(node: node.id, name: "to")] }
        return []
    }
```

`MacHost/Sources/OnAirFlow/Engine.swift`: replace the `cond.time` case body with

```swift
        case "cond.time":
            return TimeWindow(node)?.matches(event.date, calendar: calendar) ?? false
```

- [ ] **Step 4: Run the new tests**

Run: `cd MacHost && swift test --filter TimeWindowTests`
Expected: PASS (all).

- [ ] **Step 5: Run the whole OnAirFlow suite**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: everything passes except tests that pinned the old required-ness or text of `cond.time` (likely `PresentationTests` fields labels/required at lines 52-54 and the summary at 101-102, `FlowPromptTests:11`, `FlowSpecTests`). Those are updated by Tasks 2 and 3; if one fails here only because `from`/`to` are now optional, update just that assertion (`required: false` for `from`/`to`, plus a `days` field) and leave text assertions for the later tasks. `ValidatorTests:39-44` (from-only expects `missingParam(w,"to")`) must still pass unchanged.

- [ ] **Step 6: Commit**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app"
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Time window: days of the week, optional hours, midnight-owning-day rule"
```

---

### Task 2: Captions and summaries

**Files:**
- Modify: `MacHost/Sources/OnAirFlow/TimeWindow.swift` (add `caption`)
- Modify: `MacHost/Sources/OnAirFlow/Canvas/Inspector.swift` (`summary(for:kind:)`)
- Modify: `MacHost/Sources/OnAirFlow/Canvas/Presentation.swift` (`special`)
- Modify: `MacHost/Tests/OnAirFlowTests/PresentationTests.swift` (lines ~52-54 fields, ~101-102 summary; add caption tests)

**Interfaces:**
- Consumes: Task 1 `TimeWindow(_ node:)`, `KindID.time`.
- Produces: `TimeWindow.caption: String` (e.g. `"Weekdays · 09:00–18:00"`). `Inspector.summary` returns the caption for a valid `cond.time` node; `LinkCaption` shows `"IF Time window · <caption>"`. Invalid time nodes fall back to the generic text.

- [ ] **Step 1: Write the failing tests**

Add to `PresentationTests.swift` (a new `@Test`s inside the existing suite; reuse its helpers, or add the small `time(_:)` helper below):

```swift
    func timeNode(from: Int? = nil, to: Int? = nil, days: [String]? = nil) -> Node {
        var p: [String: Param] = [:]
        if let from { p["from"] = .int(from) }
        if let to { p["to"] = .int(to) }
        if let days { p["days"] = .list(days) }
        return Node(kind: "cond.time", params: p)
    }

    @Test func timeWindowCaptionsReadInWords() throws {
        func caption(_ n: Node) throws -> String { try #require(TimeWindow(n)).caption }
        #expect(try caption(timeNode(from: 9, to: 18, days: ["mon", "tue", "wed", "thu", "fri"])) == "Weekdays · 09:00–18:00")
        #expect(try caption(timeNode(days: ["sat", "sun"])) == "Weekends · all day")
        #expect(try caption(timeNode(from: 22, to: 7)) == "Every day · 22:00–07:00")
        #expect(try caption(timeNode(from: 9, to: 12, days: ["tue", "wed", "thu"])) == "Tue–Thu · 09:00–12:00")
        #expect(try caption(timeNode(days: ["mon", "wed", "fri"])) == "Mon, Wed, Fri · all day")
        #expect(try caption(timeNode(days: ["mon", "tue"])) == "Mon, Tue · all day")
        #expect(try caption(timeNode(days: TimeWindow.dayNames)) == "Every day · all day")
        #expect(try caption(timeNode()) == "Every day · all day")
        // Order in the stored list does not matter.
        #expect(try caption(timeNode(days: ["fri", "mon", "wed"])) == "Mon, Wed, Fri · all day")
    }

    @Test func timeWindowSummaryAndLinkCaptionUseTheCaption() throws {
        let kind = try #require(Catalog.v1["cond.time"])
        let n = timeNode(from: 9, to: 18, days: ["mon", "tue", "wed", "thu", "fri"])
        #expect(Inspector.summary(for: n, kind: kind) == "Weekdays · 09:00–18:00")
        // An invalid window keeps the generic per-setting text.
        #expect(Inspector.summary(for: timeNode(from: 9), kind: kind) == "From: 9")
    }
```

Also update the existing assertions: the `cond.time` fields assertion (~lines 52-54) so `from` and `to` are `required: false` and a third field `days` (label `"Days"`, control `.tags`, `required: false`) follows; the existing summary assertion (~lines 101-102, formerly `"From: 22 · To: 7"`) becomes `"Every day · 22:00–07:00"`. Run `grep -n "cond.time" MacHost/Tests/OnAirFlowTests/*.swift`; any existing link-caption assertion for `cond.time` now reads `"IF Time window · Every day · 22:00–07:00"` for from=22,to=7. Add that assertion beside the other `LinkCaption` tests, using the same helper they use, if none exists.

- [ ] **Step 2: Run to verify failure**

Run: `cd MacHost && swift test --filter PresentationTests`
Expected: FAIL (`value of type 'TimeWindow' has no member 'caption'`).

- [ ] **Step 3: Implement**

Add to `TimeWindow.swift`:

```swift
extension TimeWindow {
    /// "Weekdays · 09:00–18:00", "Weekends · all day", "Every day · 22:00–07:00".
    public var caption: String { "\(daysText) · \(hoursText)" }

    private var hoursText: String {
        guard let hours else { return "all day" }
        return String(format: "%02d:00–%02d:00", hours.from, hours.to)
    }

    private var daysText: String {
        guard let days, days.count < 7 else { return "Every day" }
        if days == Set(0...4) { return "Weekdays" }
        if days == [5, 6] { return "Weekends" }
        let names = Self.dayNames.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        var parts: [String] = []
        var run: [Int] = []
        func flush() {
            if run.count >= 3 { parts.append("\(names[run[0]])–\(names[run[run.count - 1]])") }
            else { parts += run.map { names[$0] } }
            run = []
        }
        for d in days.sorted() {
            if let last = run.last, d != last + 1 { flush() }
            run.append(d)
        }
        flush()
        return parts.joined(separator: ", ")
    }
}
```

In `Inspector.summary(for:kind:)`, first line of the body:

```swift
        if kind.id == KindID.time, let window = TimeWindow(node) { return window.caption }
```

In `Presentation.swift` `special(_:)` add before `default`:

```swift
        case KindID.time:
            return TimeWindow(rule).map { "Time window · \($0.caption)" }
```

(An invalid window returns nil, so the caller falls back to the generic text.)

- [ ] **Step 4: Run tests**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: PASS except the authoring tests Task 3 owns (`FlowPromptTests:11`).

- [ ] **Step 5: Commit**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app"
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Time window captions: Weekdays, Weekends, ranges, all day"
```

---

### Task 3: Authoring (FlowSpec and FlowPrompt)

**Files:**
- Modify: `MacHost/Sources/OnAirFlow/Authoring/FlowSpec.swift` (`parse(_:as:)` `.list` case ~line 155, `describe(_:)` `.list` case ~line 169)
- Modify: `MacHost/Sources/OnAirFlow/Authoring/FlowPrompt.swift` (`setting(_:)` `.list` case; the instructions paragraph about State behaviors)
- Modify: `MacHost/Tests/OnAirFlowTests/FlowPromptTests.swift:11`, `FlowSpecTests.swift:49,58,103-108` as needed
- Test: `MacHost/Tests/OnAirFlowTests/FlowSpecTests.swift`, `FlowPromptTests.swift`

**Interfaces:**
- Consumes: Task 1 `ParamSpec.accepts` list-with-choices rule and `ParamSpec("days", …)`.
- Produces: authored `days: "mon, fri"` (case-insensitive, comma separated) builds `.list(["mon","fri"])`; unknown names, `"monday"`, duplicates and empty throw `AuthoringFailure.badSetting` (the existing path used when `parse` returns nil). The prompt line for `cond.time` reads exactly:
  `- cond.time: Time window. Settings: from (whole number 0-23, optional), to (whole number 0-23, optional), days (some of mon, tue, wed, thu, fri, sat, sun separated by commas, optional). Outputs: yes, no.`

- [ ] **Step 1: Write the failing tests**

In `FlowSpecTests.swift` (uses the file's existing `spec(scope:blocks:links:)`, `block(_:_:_:)` and `link(_:_:)` helpers):

```swift
    @Test func timeWindowDaysBuildFromWordsAndRejectBadNames() throws {
        func built(_ days: String) throws -> Node {
            let s = spec(scope: .approval, blocks: [block("t", "cond.time", ["from": "9", "to": "18", "days": days])],
                         links: [link("start", "t")])
            return try s.build().nodes.first { $0.kind == "cond.time" }!
        }
        #expect(try built("mon, fri").list("days") == ["mon", "fri"])
        #expect(try built("Mon,FRI").list("days") == ["mon", "fri"])
        for bad in ["monday", "mon,xyz", "mon, mon", ""] {
            #expect(throws: AuthoringFailure.self) { try built(bad) }
        }
        // days alone, no hours, is allowed
        let s = spec(scope: .approval, blocks: [block("t", "cond.time", ["days": "sat, sun"])], links: [link("start", "t")])
        #expect(try s.build().nodes.first { $0.kind == "cond.time" }?.params == ["days": .list(["sat", "sun"])])
    }
```

In `FlowPromptTests.swift:11` change the expected `cond.time` line to the exact string in **Interfaces** above, and add `#expect(FlowPrompt.instructions().contains("Time window checks the time the event happened"))` (use the prompt-building entry point the neighbouring assertions already call if it is not named `instructions()`).

- [ ] **Step 2: Run to verify failure**

Run: `cd MacHost && swift test --filter "FlowSpecTests|FlowPromptTests"`
Expected: FAIL (`"Mon,FRI"` not lowercased; prompt line differs).

- [ ] **Step 3: Implement**

`FlowSpec.parse`, replace the `.list` case:

```swift
        case .list:
            let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            // A list with fixed choices (days) is matched case-insensitively; `accepts` rejects the rest.
            value = .list(spec.choices.isEmpty ? words : words.map { word in
                spec.choices.first { $0.caseInsensitiveCompare(word) == .orderedSame } ?? word
            })
```

`FlowSpec.describe`, replace the `.list` case:

```swift
        case .list: spec.choices.isEmpty ? "words separated by commas" : "some of " + spec.choices.joined(separator: ", ") + ", separated by commas"
```

`FlowPrompt.setting`, replace the `.list` case:

```swift
        case .list: spec.choices.isEmpty ? "words separated by commas" : "some of " + spec.choices.joined(separator: ", ") + " separated by commas"
```

`FlowPrompt.instructions`, add a sentence after the State/Repeated paragraph (inside the same multi-line string, same `\` line-continuation style):

```
        Time window checks the time the event happened. Set from and to together (hours 0-23; to is \
        not included), or leave both out for all day. days is optional; leave it out for every day. A \
        window that runs past midnight belongs to the day it starts on.
```

Make sure the string still compiles with the surrounding blank lines (a blank line before and after the new paragraph).

- [ ] **Step 4: Run tests**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: PASS (all).

- [ ] **Step 5: Commit**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app"
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Let authored rules set Time window days"
```

---

### Task 4: Editor model and dry-run pretend date

**Files:**
- Modify: `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift` (`toggleDay`, `setAllDay`, `hasTimeWindow`, `pretendDate`, `runDryRun`)
- Modify: `MacHost/Sources/HostCore/Flows/DryRun.swift` (`DryRunSample.moved(to:)`, `DryRun.run(…, pretendNow:)`)
- Test: `MacHost/Tests/HostCoreTests/DryRunTests.swift`, `MacHost/Tests/HostCoreTests/FlowEditorModelTests.swift`

**Interfaces:**
- Consumes: Task 1 `TimeWindow.dayNames`, `KindID.time`; `FlowEditorModel.setParam(_:_:_:)`, `addNode(_:)`, `flow.node(_:)`, `isDirty`; `FlowEvent.date` (`var`).
- Produces:
  - `FlowEditorModel.toggleDay(_ node: UUID, _ day: String)`: adds or removes `day` in the node's `days`, always stored in `dayNames` order; removing the last day removes the param. Ignores non-`cond.time` nodes and unknown day names.
  - `FlowEditorModel.setAllDay(_ node: UUID, _ allDay: Bool)`: `true` removes `from` and `to`; `false` sets `from = 9`, `to = 18` when both are absent.
  - `FlowEditorModel.hasTimeWindow: Bool` (flow contains a `cond.time` node).
  - `FlowEditorModel.pretendDate: Date?` (nil = real event times). Not an edit: leaves `isDirty` and the rule untouched.
  - `DryRunSample.moved(to date: Date) -> DryRunSample` and `DryRun.run(_:samples:catalog:pretendNow: Date? = nil)`.

- [ ] **Step 1: Write the failing tests**

In `DryRunTests.swift`:

```swift
    // 9. Pretend date
    @Test func aPretendDateFlipsTheTimeWindowOutcomeWithoutTouchingTheFlow() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time", ["from": .int(9), "to": .int(18),
                                     "days": .list(["mon", "tue", "wed", "thu", "fri"])])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let flow = b.flow(scope: .feed, name: "Work hours")
        func date(day: Int, hour: Int) -> Date {   // 1970-01-05 is a Monday, in the Mac's own calendar
            Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 5 + day, hour: hour))!
        }
        let monday = DryRun.run(flow, samples: [mail()], pretendNow: date(day: 0, hour: 10))
        let sunday = DryRun.run(flow, samples: [mail()], pretendNow: date(day: 6, hour: 10))
        #expect(monday.rows[0].matched)
        #expect(monday.rows[0].actions == ["Mute"])
        #expect(!sunday.rows[0].matched)
        // Without a pretend date nothing changes: the same call twice gives the same result.
        #expect(DryRun.run(flow, samples: [mail()]) == DryRun.run(flow, samples: [mail()]))
    }
```

In `FlowEditorModelTests.swift`:

```swift
    // 5. Editor day chips
    @Test func dayChipsToggleInOrderAndAnEmptySelectionOmitsTheParam() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.time"))
        m.toggleDay(id, "wed"); m.toggleDay(id, "mon")
        #expect(m.flow.node(id)?.list("days") == ["mon", "wed"])
        m.toggleDay(id, "wed")
        #expect(m.flow.node(id)?.list("days") == ["mon"])
        m.toggleDay(id, "mon")
        #expect(m.flow.node(id)?.params["days"] == nil)
        m.toggleDay(id, "monday")                     // unknown name: ignored
        #expect(m.flow.node(id)?.params["days"] == nil)
        #expect(!m.report.issues.contains(.badParam(node: id, name: "days")))
    }

    @Test func allDayRemovesHoursAndUntickingItSeedsWorkingHours() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.time"))
        #expect(m.flow.node(id)?.int("from") == nil)          // a new block is all day
        m.setAllDay(id, false)
        #expect(m.flow.node(id)?.int("from") == 9)
        #expect(m.flow.node(id)?.int("to") == 18)
        m.setParam(id, "from", .int(7))
        m.setAllDay(id, false)                                // already set: unchanged
        #expect(m.flow.node(id)?.int("from") == 7)
        m.setAllDay(id, true)
        #expect(m.flow.node(id)?.int("from") == nil)
        #expect(m.flow.node(id)?.int("to") == nil)
    }

    @Test func theDayControlsIgnoreOtherBlocks() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.risk"))
        m.toggleDay(id, "mon"); m.setAllDay(id, false)
        #expect(m.flow.node(id)?.params["days"] == nil)
        #expect(m.flow.node(id)?.params["from"] == nil)
    }

    @Test func pretendingATimeIsNotAnEditAndIsPassedToTheDryRun() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.time", ["days": .list(["sat", "sun"])])
        let a = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: a)
        let sample = DryRunSample(id: "x", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(b.flow(scope: .feed, name: "Weekends"), samples: [sample]); defer { removeFlowTestDir(url) }
        #expect(m.hasTimeWindow)
        let saturday = Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 10, hour: 12))!
        let monday = Calendar.current.date(from: DateComponents(year: 1970, month: 1, day: 5, hour: 12))!
        m.pretendDate = saturday
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == true)
        m.pretendDate = monday
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)
        #expect(!m.isDirty)
        #expect(m.flow.node(c)?.params == ["days": .list(["sat", "sun"])])   // the rule itself is unchanged
    }
```

- [ ] **Step 2: Run to verify failure**

Run: `cd MacHost && swift test --filter "DryRunTests|FlowEditorModelTests"`
Expected: build FAIL (`extra argument 'pretendNow'`, no `toggleDay`).

- [ ] **Step 3: Implement**

`DryRun.swift`: add to `DryRunSample`:

```swift
    /// The same sample as if it happened at `date`.
    func moved(to date: Date) -> DryRunSample {
        var e = event
        e.date = date
        return DryRunSample(id: id, label: label, event: e)
    }
```

and change `DryRun.run`'s signature and sample mapping:

```swift
    public static func run(_ flow: Flow, samples: [DryRunSample], catalog: Catalog = .v1,
                           pretendNow: Date? = nil) -> DryRunResult {
```

```swift
        let rows = samples.map { original -> DryRunRow in
            let sample = pretendNow.map(original.moved(to:)) ?? original
            let outcome = engine.run(flow, event: sample.event, state: nil)
            // … rest of the row construction unchanged, still using `sample`
```

`FlowEditorModel.swift`: add beside `whatIfApp`:

```swift
    /// Dry runs treat every event as having happened at this time. Nil = the events' own times.
    /// Not part of the rule: setting it is not an edit.
    public var pretendDate: Date?
```

add near `setBehavior`:

```swift
    public var hasTimeWindow: Bool { flow.nodes.contains { $0.kind == KindID.time } }

    /// Switches one weekday on or off for a Time window. Days are stored in week order; with none
    /// left the setting is removed (an empty list would be invalid).
    public func toggleDay(_ id: UUID, _ day: String) {
        guard let node = flow.node(id), node.kind == KindID.time, TimeWindow.dayNames.contains(day) else { return }
        var days = Set(node.list("days") ?? [])
        if !days.insert(day).inserted { days.remove(day) }
        let ordered = TimeWindow.dayNames.filter(days.contains)
        setParam(id, "days", ordered.isEmpty ? nil : .list(ordered))
    }

    /// "All day" removes the hours; turning it off starts from working hours.
    public func setAllDay(_ id: UUID, _ allDay: Bool) {
        guard let node = flow.node(id), node.kind == KindID.time else { return }
        if allDay {
            setParam(id, "from", nil); setParam(id, "to", nil)
        } else if node.int("from") == nil, node.int("to") == nil {
            setParam(id, "from", .int(9)); setParam(id, "to", .int(18))
        }
    }
```

and in `runDryRun()` pass `pretendNow: pretendDate` to `DryRun.run`.

- [ ] **Step 4: Run tests**

Run: `cd MacHost && swift test`
Expected: all pass (baseline 665 plus the new ones), no warnings.

- [ ] **Step 5: Commit**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app"
git add MacHost/Sources/HostCore MacHost/Tests/HostCoreTests
git commit -m "Editor day chips and a pretend date for dry runs"
```

---

### Task 5: Glass UI: day chips and the pretend picker

**Files:**
- Create: `MacHost/Sources/OnAirHost/Rules/TimeWindowForm.swift`
- Modify: `MacHost/Sources/OnAirHost/Rules/NodeFieldsForm.swift` (body)
- Modify: `MacHost/Sources/OnAirHost/Rules/DryRunPanel.swift` (pretend row, footnote)

**Interfaces:**
- Consumes: Task 4 `FlowEditorModel.toggleDay/setAllDay/hasTimeWindow/pretendDate/runDryRun/setParam`, Task 1 `TimeWindow`, Task 2 `TimeWindow.caption`, `KindID.time`.
- Produces: `TimeWindowForm(model:node:)`, shown by `NodeFieldsForm` for `cond.time` in both the inspector and the link picker (both already use `NodeFieldsForm`).

There is no UI test target for these views; the proof is a clean build plus a manual check (Step 3).

- [ ] **Step 1: Write the views**

Create `MacHost/Sources/OnAirHost/Rules/TimeWindowForm.swift`:

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The Time window's settings: seven day chips (none lit = every day), an "All day" switch and,
/// when it is off, two hour steppers. Reads and writes only through the editor model.
struct TimeWindowForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    private var lit: Set<String> { Set(node.list("days") ?? []) }
    private var allDay: Bool { node.int("from") == nil && node.int("to") == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Days (none lit = every day)").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(TimeWindow.dayNames, id: \.self) { chip($0) }
                }
            }
            Toggle("All day", isOn: Binding(get: { allDay }, set: { model.setAllDay(node.id, $0) }))
            if !allDay {
                hourStepper("From", "from")
                hourStepper("To", "to")
            }
            if let window = TimeWindow(node) {
                Text(window.caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chip(_ day: String) -> some View {
        let on = lit.contains(day)
        return Button { model.toggleDay(node.id, day) } label: {
            Text(day.prefix(1).uppercased() + day.dropFirst())
                .font(.system(.caption, design: .rounded, weight: on ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 26)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(.orange.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func hourStepper(_ title: String, _ name: String) -> some View {
        let hour = node.int(name) ?? 0
        return Stepper(value: Binding(get: { hour }, set: { model.setParam(node.id, name, .int($0)) }), in: 0...23) {
            Text("\(title) \(String(format: "%02d:00", hour))")
        }
    }
}
```

`NodeFieldsForm.swift`: replace the body with

```swift
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if kind.id == KindID.time {
                TimeWindowForm(model: model, node: node)
            } else {
                ForEach(Inspector.fields(for: kind), id: \.name) { fieldRow(node, $0, kind) }
            }
        }
    }
```

`DryRunPanel.swift`: inside the card's `VStack`, directly above the `ScrollView`, add

```swift
                    if model.hasTimeWindow { pretendRow }
```

add to the struct

```swift
    private var pretendRow: some View {
        HStack {
            DatePicker("Pretend it's", selection: Binding(
                get: { model.pretendDate ?? Date() },
                set: { model.pretendDate = $0; model.runDryRun() }),
                       displayedComponents: [.date, .hourAndMinute])
                .font(.caption)
            if model.pretendDate != nil {
                Button("Use real time") { model.pretendDate = nil; model.runDryRun() }.buttonStyle(.glass)
            }
        }
    }
```

and append to `footnote`: `+ (model.pretendDate == nil ? "" : " Times are set to the pretend date.")`.

- [ ] **Step 2: Build everything**

Run:

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app/MacHost" && swift build && swift test
```

Expected: build succeeds, all tests pass.

Run:

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app/Apps" && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' -derivedDataPath /private/tmp/claude-501/onair-dd build
```

Expected: `** BUILD SUCCEEDED **` with no new warnings. (`xcodegen generate` picks up the new file; commit no generated project changes if `OnAir.xcodeproj` is git-ignored.)

- [ ] **Step 3: Manual check (the controller or the user, not a subagent)**

Run the Mac app, open a rule, add a Time window: chips toggle and light up, "All day" off shows two steppers at 09:00 and 18:00, the caption under the chips matches the link chip on the canvas, and after "Run" the dry-run card shows "Pretend it's…"; picking a weekend date flips a weekday-only rule to not matching, and "Use real time" restores it. Report this as unchecked if it is not done.

- [ ] **Step 4: Commit**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app"
git add MacHost/Sources/OnAirHost
git commit -m "Glass day chips for the Time window and a pretend-time dry run"
```
